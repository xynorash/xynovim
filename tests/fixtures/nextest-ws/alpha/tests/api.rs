#[test]
fn adds_through_api() {
    assert_eq!(alpha::double(3), 6);
}

#[test]
fn api_mismatch() {
    assert_eq!(alpha::double(3), 7);
}

mod nested {
    #[test]
    fn deep_passes() {
        assert_eq!(alpha::double(1), 2);
    }
}
