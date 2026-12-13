// the same file and test names as alpha/tests/api.rs
#[test]
fn adds_through_api() {
    assert_eq!(beta::quadruple(3), 12);
}
