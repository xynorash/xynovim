//! Fixture: the second crate: slow, leaky, flaky, aborting and hanging tests.

/// ```
/// assert_eq!(beta::quadruple(1), 4);
/// ```
pub fn quadruple(x: u32) -> u32 {
    alpha::double(alpha::double(x))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;
    use std::thread::sleep;
    use std::time::Duration;

    // the same module path as a test of crate alpha: two different tests
    #[test]
    fn passes() {
        assert_eq!(quadruple(2), 8);
    }

    #[test]
    fn slow_one() {
        sleep(Duration::from_millis(1400));
    }

    // leaves a child process behind that holds stdout open: nextest calls that a leak
    #[test]
    fn leaky() {
        #[allow(clippy::zombie_processes)]
        Command::new("sleep").arg("2").spawn().unwrap();
    }

    // fails on the first nextest attempt only (profile ci retries it)
    #[test]
    fn flaky() {
        assert_ne!(std::env::var("NEXTEST_ATTEMPT").as_deref(), Ok("1"), "first attempt fails");
    }

    // longer than ci's two slow periods: terminated there, merely slow elsewhere
    #[test]
    fn hangs() {
        sleep(Duration::from_secs(4));
    }

    #[test]
    fn aborts() {
        if std::env::var_os("NEXTEST_EXECUTION_MODE").is_some() {
            eprintln!("aborting the process");
            std::process::abort();
        }
    }
}
