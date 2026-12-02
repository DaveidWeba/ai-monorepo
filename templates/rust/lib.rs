pub fn greet(name: &str) -> String {
    format!("Hello from {{PROJECT_NAME}}, {name}!")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn greet_returns_expected_message() {
        assert_eq!(greet("world"), "Hello from {{PROJECT_NAME}}, world!");
    }
}
