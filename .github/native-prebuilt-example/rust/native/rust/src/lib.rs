#[no_mangle]
pub extern "C" fn rust_twice_calc(n: i64) -> i64 {
    n.saturating_mul(2)
}
