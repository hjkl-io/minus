#!/usr/bin/env python3
"""Validate the hand-written GraphQL operations against the frozen schema.

`generate-graphql-types.py` keeps the generated Swift models in step with
`schema/schema.graphql`. The operations and selection sets in
`Sources/MinusEmailCore/GraphQL/Operations.swift` are hand-written, so this script
parses that Swift source, resolves the `Fragments` constants, and checks every
operation and fragment against the schema:

- operations, fields, arguments, enums, and input types exist;
- required arguments are supplied and unknown arguments are rejected;
- leaf fields have no selection set and composite fields have one;
- fragment type conditions exist and overlap the enclosing type;
- every fragment is used and every declared variable is used and declared.

No third-party packages are required, which keeps the `swift-core` CI job on
the stock `python3` it already installs.

Usage:
    python3 scripts/validate-graphql-operations.py [--schema PATH] [--ops PATH]
"""

from __future__ import annotations

import argparse
import pathlib
import re
import sys
import textwrap

OPERATION_KEYWORDS = {"query", "mutation", "subscription"}
ROOT_KINDS = {"query", "mutation", "subscription"}
LEAF_KINDS = {"scalar", "enum"}
DIRECTIVE_LOCATIONS = {
    "QUERY",
    "MUTATION",
    "SUBSCRIPTION",
    "FIELD",
    "FRAGMENT_DEFINITION",
    "FRAGMENT_SPREAD",
    "INLINE_FRAGMENT",
    "VARIABLE_DEFINITION",
    "SCHEMA",
    "SCALAR",
    "OBJECT",
    "FIELD_DEFINITION",
    "ARGUMENT_DEFINITION",
    "INTERFACE",
    "UNION",
    "ENUM",
    "ENUM_VALUE",
    "INPUT_OBJECT",
    "INPUT_FIELD_DEFINITION",
}


class GraphQLError(Exception):
    pass


# ---------------------------------------------------------------------------
# Lexer
# ---------------------------------------------------------------------------


def lex(text: str) -> list[tuple[str, str]]:
    tokens: list[tuple[str, str]] = []
    i = 0
    length = len(text)
    while i < length:
        char = text[i]
        if char in " \t\r\n,\ufeff":
            i += 1
            continue
        if char == "#":
            newline = text.find("\n", i)
            i = length if newline < 0 else newline + 1
            continue
        if text.startswith('"""', i):
            end = text.find('"""', i + 3)
            if end < 0:
                raise GraphQLError("unterminated block string")
            tokens.append(("STRING", text[i + 3 : end]))
            i = end + 3
            continue
        if char == '"':
            end = i + 1
            while end < length and text[end] != '"':
                end += 2 if text[end] == "\\" else 1
            if end >= length:
                raise GraphQLError("unterminated string")
            tokens.append(("STRING", text[i + 1 : end]))
            i = end + 1
            continue
        if char.isalpha() or char == "_":
            end = i + 1
            while end < length and (text[end].isalnum() or text[end] == "_"):
                end += 1
            tokens.append(("NAME", text[i:end]))
            i = end
            continue
        if char.isdigit() or char == "-":
            end = i + 1
            while end < length and (text[end].isdigit() or text[end] in ".eE+-"):
                end += 1
            tokens.append(("NUMBER", text[i:end]))
            i = end
            continue
        if text.startswith("...", i):
            tokens.append(("PUNCT", "..."))
            i += 3
            continue
        if char in "!$&():=@[]{|}":
            tokens.append(("PUNCT", char))
            i += 1
            continue
        raise GraphQLError(f"unexpected character {char!r}")
    tokens.append(("EOF", ""))
    return tokens


class TokenStream:
    def __init__(self, tokens: list[tuple[str, str]]):
        self.tokens = tokens
        self.index = 0

    def peek(self) -> tuple[str, str]:
        return self.tokens[self.index]

    def advance(self) -> tuple[str, str]:
        token = self.tokens[self.index]
        self.index += 1
        return token

    def at(self, value: str) -> bool:
        return self.peek() == ("PUNCT", value) or self.peek() == ("NAME", value)

    def accept(self, value: str) -> bool:
        if self.at(value):
            self.index += 1
            return True
        return False

    def expect(self, value: str) -> None:
        if not self.accept(value):
            raise GraphQLError(f"expected {value!r}, found {self.peek()[1]!r}")

    def name(self) -> str:
        kind, value = self.peek()
        if kind != "NAME":
            raise GraphQLError(f"expected a name, found {value!r}")
        self.index += 1
        return value

    def skip_value(self) -> None:
        kind, value = self.peek()
        if kind == "PUNCT" and value == "$":
            self.advance()
            self.name()
        elif kind == "PUNCT" and value == "[":
            self.advance()
            while not self.accept("]"):
                self.skip_value()
        elif kind == "PUNCT" and value == "{":
            self.advance()
            while not self.accept("}"):
                self.name()
                self.expect(":")
                self.skip_value()
        else:
            self.advance()

    def skip_arguments(self) -> None:
        if not self.accept("("):
            return
        while not self.accept(")"):
            self.name()
            self.expect(":")
            self.skip_value()

    def skip_argument_definitions(self) -> None:
        """Skip `name: Type = default` argument definitions on a directive."""
        if not self.accept("("):
            return
        while not self.accept(")"):
            self.name()
            self.expect(":")
            parse_type(self)
            if self.accept("="):
                self.skip_value()

    def skip_directives(self) -> None:
        while self.accept("@"):
            self.name()
            self.skip_arguments()


def parse_type(stream: TokenStream):
    if stream.accept("["):
        inner = parse_type(stream)
        stream.expect("]")
        result = ("list", inner)
    else:
        result = ("named", stream.name())
    if stream.accept("!"):
        result = ("nonnull", result)
    return result


def named_type(ref) -> str:
    while ref[0] in ("nonnull", "list"):
        ref = ref[1]
    return ref[1]


def is_nonnull(ref) -> bool:
    return ref[0] == "nonnull"


# ---------------------------------------------------------------------------
# Schema
# ---------------------------------------------------------------------------


class Schema:
    def __init__(self):
        self.types: dict[str, dict] = {}
        self.roots: dict[str, str] = {}

    def kind(self, name: str):
        entry = self.types.get(name)
        return entry["kind"] if entry else None

    def fields(self, name: str) -> dict:
        entry = self.types.get(name)
        return entry.get("fields", {}) if entry else {}

    def members(self, name: str) -> set[str]:
        entry = self.types.get(name)
        return entry.get("members", set()) if entry else set()


def parse_schema(text: str) -> Schema:
    stream = TokenStream(lex(text))
    schema = Schema()
    while stream.peek()[0] != "EOF":
        if stream.peek()[0] == "STRING":
            stream.advance()
            continue
        keyword = stream.name()
        if keyword == "schema":
            stream.expect("{")
            while not stream.accept("}"):
                operation = stream.name()
                stream.expect(":")
                schema.roots[operation] = stream.name()
        elif keyword in ("type", "interface"):
            name = stream.name()
            if stream.accept("implements"):
                stream.name()
                while stream.accept("&"):
                    stream.name()
            fields = {}
            stream.expect("{")
            while not stream.accept("}"):
                if stream.peek()[0] == "STRING":
                    stream.advance()
                    continue
                field_name = stream.name()
                arguments = {}
                if stream.accept("("):
                    while not stream.accept(")"):
                        if stream.peek()[0] == "STRING":
                            stream.advance()
                            continue
                        argument_name = stream.name()
                        stream.expect(":")
                        argument_type = parse_type(stream)
                        has_default = False
                        if stream.accept("="):
                            has_default = True
                            stream.skip_value()
                        arguments[argument_name] = (argument_type, has_default)
                stream.expect(":")
                field_type = parse_type(stream)
                stream.skip_directives()
                fields[field_name] = {"type": field_type, "args": arguments}
            schema.types[name] = {
                "kind": "object" if keyword == "type" else "interface",
                "fields": fields,
            }
        elif keyword == "input":
            name = stream.name()
            fields = {}
            stream.expect("{")
            while not stream.accept("}"):
                if stream.peek()[0] == "STRING":
                    stream.advance()
                    continue
                field_name = stream.name()
                stream.expect(":")
                fields[field_name] = parse_type(stream)
                if stream.accept("="):
                    stream.skip_value()
                stream.skip_directives()
            schema.types[name] = {"kind": "input", "fields": fields}
        elif keyword == "enum":
            name = stream.name()
            values = set()
            stream.expect("{")
            while not stream.accept("}"):
                if stream.peek()[0] == "STRING":
                    stream.advance()
                    continue
                values.add(stream.name())
                stream.skip_directives()
            schema.types[name] = {"kind": "enum", "values": values}
        elif keyword == "scalar":
            schema.types[stream.name()] = {"kind": "scalar"}
        elif keyword == "union":
            name = stream.name()
            stream.expect("=")
            members = {stream.name()}
            while stream.accept("|"):
                members.add(stream.name())
            schema.types[name] = {"kind": "union", "members": members}
        elif keyword == "directive":
            stream.expect("@")
            stream.name()
            stream.skip_argument_definitions()
            stream.expect("on")
            stream.name()
            while stream.accept("|"):
                stream.name()
        elif keyword == "extend":
            # No extensions in the frozen contract; ignore the rest of the line.
            while stream.peek()[0] not in ("EOF",):
                if stream.at("{") or stream.at("="):
                    break
                stream.advance()
        else:
            raise GraphQLError(f"unknown schema definition {keyword!r}")

    for scalar in ("ID", "String", "Int", "Float", "Boolean"):
        schema.types.setdefault(scalar, {"kind": "scalar"})

    for operation, root in schema.roots.items():
        if root not in schema.types:
            raise GraphQLError(f"schema root {operation} points at unknown type {root}")
    return schema


# ---------------------------------------------------------------------------
# Executable documents
# ---------------------------------------------------------------------------


class Operation:
    def __init__(self, kind, name, variables, selection):
        self.kind = kind
        self.name = name
        self.variables = variables
        self.selection = selection


class Fragment:
    def __init__(self, name, type_condition, selection):
        self.name = name
        self.type_condition = type_condition
        self.selection = selection


def parse_value_variables(stream: TokenStream, used: list[str]) -> None:
    kind, value = stream.peek()
    if kind == "PUNCT" and value == "$":
        stream.advance()
        used.append(stream.name())
    elif kind == "PUNCT" and value == "[":
        stream.advance()
        while not stream.accept("]"):
            parse_value_variables(stream, used)
    elif kind == "PUNCT" and value == "{":
        stream.advance()
        while not stream.accept("}"):
            stream.name()
            stream.expect(":")
            parse_value_variables(stream, used)
    else:
        stream.advance()


def parse_arguments(stream: TokenStream) -> dict[str, list[str]]:
    arguments: dict[str, list[str]] = {}
    if not stream.accept("("):
        return arguments
    while not stream.accept(")"):
        name = stream.name()
        stream.expect(":")
        used: list[str] = []
        parse_value_variables(stream, used)
        if name in arguments:
            raise GraphQLError(f"duplicate argument {name!r}")
        arguments[name] = used
    return arguments


def parse_selection_set(stream: TokenStream) -> list:
    selections = []
    stream.expect("{")
    while not stream.accept("}"):
        if stream.accept("..."):
            if stream.accept("on"):
                type_condition = stream.name()
                stream.skip_directives()
                selections.append(
                    ("inline", type_condition, parse_selection_set(stream))
                )
            elif stream.at("{"):
                stream.skip_directives()
                selections.append(("inline", None, parse_selection_set(stream)))
            else:
                name = stream.name()
                stream.skip_directives()
                selections.append(("spread", name))
            continue
        first = stream.name()
        if stream.accept(":"):
            field_name = stream.name()
        else:
            field_name = first
        arguments = parse_arguments(stream)
        stream.skip_directives()
        sub_selection = None
        if stream.at("{"):
            sub_selection = parse_selection_set(stream)
        selections.append(("field", field_name, arguments, sub_selection))
    return selections


def parse_executable(text: str) -> tuple[list[Operation], dict[str, Fragment]]:
    stream = TokenStream(lex(text))
    operations: list[Operation] = []
    fragments: dict[str, Fragment] = {}
    while stream.peek()[0] != "EOF":
        keyword = stream.name()
        if keyword in OPERATION_KEYWORDS:
            name = None
            if stream.peek()[0] == "NAME":
                name = stream.name()
            variables = {}
            if stream.accept("("):
                while not stream.accept(")"):
                    stream.expect("$")
                    variable_name = stream.name()
                    stream.expect(":")
                    variables[variable_name] = parse_type(stream)
                    if stream.accept("="):
                        stream.skip_value()
            stream.skip_directives()
            operations.append(
                Operation(keyword, name, variables, parse_selection_set(stream))
            )
        elif keyword == "fragment":
            name = stream.name()
            stream.expect("on")
            type_condition = stream.name()
            stream.skip_directives()
            fragments[name] = Fragment(
                name, type_condition, parse_selection_set(stream)
            )
        else:
            raise GraphQLError(f"unexpected definition {keyword!r}")
    return operations, fragments


# ---------------------------------------------------------------------------
# Validation
# ---------------------------------------------------------------------------


def types_overlap(schema: Schema, left: str, right: str) -> bool:
    if left == right:
        return True
    if schema.kind(left) == "union" and right in schema.members(left):
        return True
    if schema.kind(right) == "union" and left in schema.members(right):
        return True
    return False


class Validator:
    def __init__(self, schema: Schema, fragments: dict[str, Fragment]):
        self.schema = schema
        self.fragments = fragments
        self.used_fragments: set[str] = set()
        self.variables: dict[str, object] = {}
        self.used_variables: set[str] = set()

    def validate(self, operations: list[Operation]) -> None:
        for operation in operations:
            root = self.schema.roots.get(operation.kind)
            if root is None:
                raise GraphQLError(f"schema has no root for {operation.kind}")
            self.variables = operation.variables
            self.used_variables = set()
            for name, ref in operation.variables.items():
                base = named_type(ref)
                if base not in self.schema.types:
                    raise GraphQLError(
                        f"{operation.kind} {operation.name}: variable ${name} uses unknown type {base}"
                    )
            self.validate_selection(
                root,
                operation.selection,
                f"{operation.kind} {operation.name}",
                (),
            )
            unused = set(operation.variables) - self.used_variables
            if unused:
                raise GraphQLError(
                    f"{operation.kind} {operation.name}: unused variables {sorted(unused)}"
                )
        unused_fragments = set(self.fragments) - self.used_fragments
        if unused_fragments:
            raise GraphQLError(f"unused fragments {sorted(unused_fragments)}")

    def validate_selection(self, parent: str, selections, path: str, visiting) -> None:
        parent_kind = self.schema.kind(parent)
        if parent_kind in LEAF_KINDS or parent_kind is None:
            raise GraphQLError(f"{path}: cannot select fields on {parent}")
        fields = self.schema.fields(parent)
        for selection in selections:
            if selection[0] == "field":
                _, field_name, arguments, sub_selection = selection
                field = fields.get(field_name)
                if field is None:
                    raise GraphQLError(
                        f"{path}: field {field_name!r} does not exist on {parent}"
                    )
                field_args = field["args"]
                for argument_name, variables in arguments.items():
                    if argument_name not in field_args:
                        raise GraphQLError(
                            f"{path}.{field_name}: unknown argument {argument_name!r}"
                        )
                    for variable in variables:
                        self.use_variable(path, variable)
                for argument_name, (argument_type, has_default) in field_args.items():
                    if is_nonnull(argument_type) and not has_default:
                        if argument_name not in arguments:
                            raise GraphQLError(
                                f"{path}.{field_name}: missing required argument {argument_name!r}"
                            )
                child = named_type(field["type"])
                child_kind = self.schema.kind(child)
                if child_kind is None:
                    raise GraphQLError(
                        f"{path}.{field_name}: unknown field type {child}"
                    )
                if child_kind in LEAF_KINDS:
                    if sub_selection is not None:
                        raise GraphQLError(
                            f"{path}.{field_name}: {child} is a leaf and takes no selection set"
                        )
                else:
                    if sub_selection is None:
                        raise GraphQLError(
                            f"{path}.{field_name}: {child} needs a selection set"
                        )
                    self.validate_selection(
                        child,
                        sub_selection,
                        f"{path}.{field_name}",
                        visiting,
                    )
            elif selection[0] == "spread":
                _, fragment_name = selection
                fragment = self.fragments.get(fragment_name)
                if fragment is None:
                    raise GraphQLError(
                        f"{path}: unknown fragment {fragment_name!r}"
                    )
                self.used_fragments.add(fragment_name)
                if fragment.type_condition not in self.schema.types:
                    raise GraphQLError(
                        f"fragment {fragment_name}: unknown type {fragment.type_condition}"
                    )
                if not types_overlap(self.schema, parent, fragment.type_condition):
                    raise GraphQLError(
                        f"{path}: fragment {fragment_name} on {fragment.type_condition} "
                        f"cannot spread inside {parent}"
                    )
                if fragment_name in visiting:
                    raise GraphQLError(
                        f"fragment cycle: {' -> '.join((*visiting, fragment_name))}"
                    )
                self.validate_selection(
                    fragment.type_condition,
                    fragment.selection,
                    f"fragment {fragment_name}",
                    (*visiting, fragment_name),
                )
            else:
                _, type_condition, sub_selection = selection
                target = type_condition or parent
                if target not in self.schema.types:
                    raise GraphQLError(f"{path}: inline fragment on unknown type {target}")
                if not types_overlap(self.schema, parent, target):
                    raise GraphQLError(
                        f"{path}: inline fragment on {target} cannot appear inside {parent}"
                    )
                self.validate_selection(target, sub_selection, f"{path} (inline)", visiting)

    def use_variable(self, path: str, variable: str) -> None:
        if variable not in self.variables:
            raise GraphQLError(f"{path}: undefined variable ${variable}")
        self.used_variables.add(variable)


# ---------------------------------------------------------------------------
# Swift source extraction
# ---------------------------------------------------------------------------


def dedent_literal(body: str) -> str:
    return textwrap.dedent("\n".join(body.splitlines())).strip("\n")


def extract_fragments(source: str) -> tuple[dict[str, str], dict[str, list[str]]]:
    match = re.search(r"private enum Fragments \{(.*?)\n\}", source, re.S)
    if not match:
        raise GraphQLError("could not find `private enum Fragments`")
    body = match.group(1)
    fragments = {
        name: dedent_literal(content)
        for name, content in re.findall(
            r'static let (\w+) = """\n(.*?)\n\s*"""', body, re.S
        )
    }
    groups = {
        name: [item.strip() for item in items.split(",") if item.strip()]
        for name, items in re.findall(
            r"static let (\w+) = \[([^\]]*)\]\s*\.joined\(separator:", body
        )
    }
    return fragments, groups


def extract_documents(
    source: str,
    fragments: dict[str, str],
    groups: dict[str, list[str]],
) -> list[tuple[str, str, str]]:
    resolving: set[str] = set()

    def resolve(name: str) -> str:
        if name in fragments:
            return fragments[name]
        if name in groups:
            if name in resolving:
                raise GraphQLError(f"fragment group cycle at {name}")
            resolving.add(name)
            text = "\n\n".join(resolve(item) for item in groups[name])
            resolving.discard(name)
            return text
        raise GraphQLError(f"unknown fragment constant {name}")

    documents = []
    for match in re.finditer(
        r"public enum (\w+): GraphQLOperation \{(.*?)\n\}", source, re.S
    ):
        enum_name, body = match.groups()
        operation_match = re.search(
            r'public static let operationName = "([^"]+)"', body
        )
        document_match = re.search(
            r'public static let document = """\n(.*?)\n\s*"""', body, re.S
        )
        if not operation_match or not document_match:
            raise GraphQLError(f"{enum_name}: missing operationName or document")
        document = dedent_literal(document_match.group(1))
        document = re.sub(
            r"\\\(Fragments\.(\w+)\)", lambda found: resolve(found.group(1)), document
        )
        documents.append((enum_name, operation_match.group(1), document))
    if not documents:
        raise GraphQLError("no GraphQLOperation documents found")
    return documents


# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------


def main() -> int:
    here = pathlib.Path(__file__).resolve().parent
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--schema",
        type=pathlib.Path,
        default=here.parent.parent / "schema" / "schema.graphql",
    )
    parser.add_argument(
        "--ops",
        type=pathlib.Path,
        default=here.parent / "Sources" / "MinusEmailCore" / "GraphQL" / "Operations.swift",
    )
    args = parser.parse_args()

    try:
        schema = parse_schema(args.schema.read_text())
        source = args.ops.read_text()
        fragments, groups = extract_fragments(source)
        documents = extract_documents(source, fragments, groups)
        total_operations = 0
        for enum_name, expected_name, document in documents:
            operations, parsed_fragments = parse_executable(document)
            if len(operations) != 1:
                raise GraphQLError(
                    f"{enum_name}: expected one operation, found {len(operations)}"
                )
            operation = operations[0]
            if operation.name != expected_name:
                raise GraphQLError(
                    f"{enum_name}: operationName {expected_name!r} does not match "
                    f"document operation {operation.name!r}"
                )
            Validator(schema, parsed_fragments).validate(operations)
            total_operations += 1
        print(
            f"validated {total_operations} GraphQL operations against "
            f"{args.schema.name}"
        )
        return 0
    except (GraphQLError, OSError) as error:
        print(f"GraphQL operation validation failed: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
