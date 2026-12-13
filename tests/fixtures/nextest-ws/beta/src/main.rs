fn main() {
    println!("{}", beta::quadruple(1));
}

#[cfg(test)]
mod tests {
    #[test]
    fn bin_test() {
        assert_eq!(beta::quadruple(3), 12);
    }
}
