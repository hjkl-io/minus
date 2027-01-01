use super::*;

#[test]
fn upload_file_names_are_percent_decoded() {
    let name = |query: &str| query_value(Some(query), "filename");
    assert_eq!(name("filename=report.pdf"), "report.pdf");
    assert_eq!(
        name("x=1&filename=R%C3%A9sum%C3%A9%20%E6%97%A5%E6%9C%AC.pdf&y=2"),
        "Résumé 日本.pdf"
    );
    // A plus is a plus, and an escaped one too.
    assert_eq!(name("filename=a+b%2Bc.txt"), "a+b+c.txt");
    assert_eq!(name("filename=a%26b%3Dc.txt"), "a&b=c.txt");
    // Not an escape, so not touched; bytes that are not UTF-8 are replaced.
    assert_eq!(name("filename=100%.txt"), "100%.txt");
    assert_eq!(name("filename=50%zz"), "50%zz");
    assert_eq!(name("filename=%FF.txt"), "\u{FFFD}.txt");
    assert_eq!(name("other=x"), "");
    assert_eq!(name("filename"), "");
    assert_eq!(query_value(None, "filename"), "");
}
