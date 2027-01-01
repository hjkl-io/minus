#!/usr/bin/env python3
"""Generate Swift model types from the frozen GraphQL schema.

The server owns the contract in `schema/schema.graphql`. This script turns the
object, input, and enum definitions into Codable Swift structs so the Mac and
iPhone clients cannot drift from the server. Root operation types (Query,
Mutation, Subscription) are skipped; operations and their selection sets are
hand-written in `GraphQL/Operations.swift`.

Usage:
    python3 scripts/generate-graphql-types.py [--check] [SCHEMA] [OUTPUT]

`--check` exits non-zero when the checked-in output is stale, which is what CI
runs.
"""

from __future__ import annotations

import argparse
import pathlib
import re
import sys

SCALARS = {
    "ID": "String",
    "String": "String",
    "Int": "Int",
    "Boolean": "Bool",
    "Float": "Double",
    # Hand-written in GraphQL/GraphQLDateTime.swift so we do not regenerate it.
    "DateTime": "GraphQLDateTime",
}

SKIP_TYPES = {"Query", "Mutation", "Subscription"}

# Avoid collisions with Foundation/SwiftUI names in the apps
# (Foundation.Thread, Foundation.Calendar, SwiftUI.Label). Keeping the wire names here would force
# every UI file to qualify them.
RENAMES = {
    "Attachment": "MailAttachment",
    "Calendar": "EventCalendar",
    "Label": "MailLabel",
    "Message": "MailMessage",
    "Thread": "MailThread",
}

SWIFT_KEYWORDS = {
    "associatedtype", "class", "deinit", "enum", "extension", "fileprivate",
    "func", "import", "init", "inout", "internal", "let", "open", "operator",
    "private", "protocol", "public", "rethrows", "static", "struct",
    "subscript", "typealias", "var", "break", "case", "continue", "default",
    "defer", "do", "else", "fallthrough", "for", "guard", "if", "in", "repeat",
    "return", "switch", "where", "while", "as", "Any", "catch", "false", "is",
    "nil", "super", "self", "Self", "throw", "throws", "true", "try", "actor",
    "async", "await", "some", "any",
}


def strip_descriptions(text: str) -> str:
    text = re.sub(r'""".*?"""', "", text, flags=re.S)
    text = re.sub(r'#[^\n]*', "", text)
    return text


def parse_blocks(text: str):
    """Yield (kind, name, body) for every top-level definition."""
    lines = text.splitlines()
    i = 0
    while i < len(lines):
        match = re.match(r"^(type|input|enum|scalar)\s+(\w+)(.*)$", lines[i])
        if not match:
            i += 1
            continue
        kind, name, tail = match.groups()
        if "{" in tail:
            body = []
            i += 1
            while i < len(lines) and lines[i].strip() != "}":
                body.append(lines[i])
                i += 1
            i += 1
            yield kind, name, "\n".join(body)
        else:
            yield kind, name, ""
            i += 1


def parse_type(raw: str):
    """Return (swift_type, is_optional)."""
    raw = raw.strip()
    if raw.endswith("!"):
        inner, _ = parse_type(raw[:-1])
        return inner, False
    if raw.startswith("[") and raw.endswith("]"):
        inner, _ = parse_type(raw[1:-1])
        return f"[{inner}]", True
    return SCALARS.get(raw, RENAMES.get(raw, raw)), True


def camel_case(value: str) -> str:
    parts = [part for part in re.split(r"[_\s]+", value) if part]
    if not parts:
        return value
    head = parts[0].lower()
    if len(parts) == 1:
        # ACRONYM -> acronym; R2 -> r2.
        return head
    return head + "".join(part[:1].upper() + part[1:].lower() for part in parts[1:])


def escape(name: str) -> str:
    return f"`{name}`" if name in SWIFT_KEYWORDS else name


def parse_fields(body: str):
    fields = []
    for line in body.splitlines():
        line = line.strip()
        if not line or line.startswith("}"):
            continue
        match = re.match(r"^(\w+)\s*:\s*(.+?)\s*$", line)
        if match:
            fields.append(match.groups())
    return fields


def emit_enum(name: str, body: str) -> str:
    cases = []
    for line in body.splitlines():
        raw = line.strip()
        if not raw or not re.match(r"^[A-Z0-9_]+$", raw):
            continue
        cases.append((camel_case(raw), raw))
    if not cases:
        raise SystemExit(f"enum {name} has no cases")
    swift_name = RENAMES.get(name, name)
    lines = [f"public enum {swift_name}: String, Codable, CaseIterable, Sendable {{"]
    for case_name, raw in cases:
        lines.append(f'    case {escape(case_name)} = "{raw}"')
    lines.append("}")
    return "\n".join(lines)


def emit_struct(name: str, body: str, kind: str) -> str:
    fields = parse_fields(body)
    if not fields:
        raise SystemExit(f"{kind} {name} has no fields")
    properties = []
    arguments = []
    assignments = []
    for raw_name, raw_type in fields:
        swift_type, optional = parse_type(raw_type)
        if optional and not swift_type.endswith("?"):
            swift_type += "?"
        prop = escape(raw_name)
        properties.append(f"    public let {prop}: {swift_type}")
        # Output types only: a new optional field leaves existing callers
        # as they are. Inputs stay explicit so no argument is forgotten.
        default = " = nil" if optional and kind == "type" else ""
        arguments.append(f"{prop}: {swift_type}{default}")
        assignments.append(f"        self.{prop} = {prop}")
    swift_name = RENAMES.get(name, name)
    lines = [
        f"public struct {swift_name}: Codable, Equatable, Sendable {{",
        *properties,
        "",
        f"    public init({', '.join(arguments)}) {{",
        *assignments,
        "    }",
        "}",
    ]
    return "\n".join(lines)


def generate(schema_path: pathlib.Path) -> str:
    text = strip_descriptions(schema_path.read_text())
    chunks = []
    for kind, name, body in parse_blocks(text):
        if name in SKIP_TYPES:
            continue
        if kind == "scalar":
            if name != "DateTime":
                raise SystemExit(f"unknown scalar {name}: add it to SCALARS")
            continue
        if kind == "enum":
            chunks.append(emit_enum(name, body))
        else:
            chunks.append(emit_struct(name, body, kind))
    header = (
        "// Generated by core/scripts/generate-graphql-types.py from\n"
        "// schema/schema.graphql. Do not edit by hand; run the generator and\n"
        "// commit the result.\n"
        "\n"
        "// swift-format-ignore-file\n"
    )
    return header + "\n\n".join(chunks) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    parser.add_argument(
        "schema",
        nargs="?",
        default="../../schema/schema.graphql",
        type=pathlib.Path,
    )
    parser.add_argument(
        "output",
        nargs="?",
        default="../Sources/MinusEmailCore/GraphQL/GraphQLTypes.generated.swift",
        type=pathlib.Path,
    )
    args = parser.parse_args()

    schema = args.schema
    output = args.output
    if not schema.is_absolute():
        schema = (pathlib.Path(__file__).resolve().parent / schema).resolve()
    if not output.is_absolute():
        output = (pathlib.Path(__file__).resolve().parent / output).resolve()

    generated = generate(schema)
    if args.check:
        current = output.read_text() if output.exists() else ""
        if current != generated:
            print(f"{output} is out of date; run {pathlib.Path(__file__).name}", file=sys.stderr)
            return 1
        print(f"{output} is up to date")
        return 0

    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(generated)
    print(f"wrote {output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
