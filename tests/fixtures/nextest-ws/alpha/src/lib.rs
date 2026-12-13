//! Fixture: one of two crates of a workspace whose tests fail in every way the results panel knows.

/// Doubles a number.
///
/// ```
/// assert_eq!(alpha::double(2), 4);
/// ```
///
/// ```
/// assert_eq!(alpha::double(2), 5, "doc arithmetic");
/// ```
///
/// ```ignore
/// alpha::double(0);
/// ```
///
/// ```no_run
/// alpha::double(1);
/// ```
///
/// ```compile_fail
/// let x: u32 = alpha::double("no");
/// ```
pub fn double(x: u32) -> u32 {
    x * 2
}

#[cfg(test)]
mod extra;

#[derive(Debug, PartialEq)]
pub struct Config {
    pub name: String,
    pub ports: Vec<u16>,
    pub on: bool,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn passes() {
        assert_eq!(double(2), 4);
    }

    #[test]
    fn vec_mismatch() {
        println!("probing before the check");
        // cargo and nextest run a test in its package's directory: a debugger has to as well
        let here = std::path::Path::new("src/extra.rs").exists() && std::env::var_os("CARGO_MANIFEST_DIR").is_some();
        assert!(here, "not run as cargo runs it");
        assert_eq!(vec![1, 2, 3], vec![1, 2, 4], "ports differ");
    }

    #[test]
    fn string_mismatch() {
        assert_eq!("connection refused", "connection reset");
    }

    #[test]
    fn struct_mismatch() {
        let a = Config { name: "a".into(), ports: vec![1, 2], on: true };
        let b = Config { name: "a".into(), ports: vec![1, 3], on: true };
        assert_eq!(a, b);
    }

    #[test]
    fn same_but_ne() {
        assert_ne!(double(1), 2);
    }

    #[test]
    fn plain_panic() {
        let v: Vec<u8> = Vec::new();
        eprintln!("about to index an empty vec");
        let _ = v[3];
    }

    #[test]
    fn multiline_message() {
        panic!("first line\nsecond line\nthird line");
    }

    #[test]
    fn returns_err() -> Result<(), String> {
        Err("the operation failed".into())
    }

    #[test]
    fn prints_and_passes() {
        println!("hello from a passing test");
        // what a test prints must never be read as a status line of the runner
        println!("        FAIL [   9.999s] alpha tests::not_a_test");
    }

    #[test]
    #[ignore = "needs a network"]
    fn ignored_one() {}

    #[test]
    #[should_panic(expected = "boom")]
    fn expected_panic() {
        panic!("boom");
    }
}
