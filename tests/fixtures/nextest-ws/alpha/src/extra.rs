//! A module file whose tests sit at its top level and in two sibling modules: "run file" means all of them.

#[test]
fn top_level() {}

mod one {
    #[test]
    fn works() {}
}

mod two {
    #[test]
    fn works() {}
}
