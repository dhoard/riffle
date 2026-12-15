use crate::errors::AccessError;
use std::cmp::Ordering;
use std::fmt;

pub const EXP_MIN: i64 = -2147483647;
pub const EXP_MAX: i64 = 2147483648;

/// A normalized exact decimal: (-1)^negative * coefficient * 10^exponent (§13.2).
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct Decimal {
    pub negative: bool,
    pub coefficient: String,
    pub exponent: i64,
}

impl Decimal {
    pub fn from_i64(value: i64) -> Decimal {
        if value == 0 {
            return Decimal {
                negative: false,
                coefficient: "0".to_string(),
                exponent: 0,
            };
        }
        let negative = value < 0;
        let digits = value.unsigned_abs().to_string();
        let stripped = digits.trim_end_matches('0').to_string();
        let exponent = (digits.len() - stripped.len()) as i64;
        Decimal {
            negative,
            coefficient: stripped,
            exponent,
        }
    }

    pub fn is_zero(&self) -> bool {
        self.coefficient == "0"
    }

    pub fn key(&self) -> String {
        format!("{}E{}", self.coefficient, self.exponent)
    }

    pub fn compare(&self, other: &Decimal) -> Ordering {
        let sign = |d: &Decimal| -> i32 {
            if d.is_zero() {
                0
            } else if d.negative {
                -1
            } else {
                1
            }
        };
        let sa = sign(self);
        let sb = sign(other);
        if sa != sb {
            return sa.cmp(&sb);
        }
        if sa == 0 {
            return Ordering::Equal;
        }
        let adj_a = self.coefficient.len() as i64 + self.exponent;
        let adj_b = other.coefficient.len() as i64 + other.exponent;
        let mag = if adj_a != adj_b {
            adj_a.cmp(&adj_b)
        } else {
            let width = self.coefficient.len().max(other.coefficient.len());
            let ca = format!(
                "{}{}",
                self.coefficient,
                "0".repeat(width - self.coefficient.len())
            );
            let cb = format!(
                "{}{}",
                other.coefficient,
                "0".repeat(width - other.coefficient.len())
            );
            ca.cmp(&cb)
        };
        if sa > 0 {
            mag
        } else {
            mag.reverse()
        }
    }
}

impl fmt::Display for Decimal {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        if self.negative {
            write!(f, "-{}E{}", self.coefficient, self.exponent)
        } else {
            write!(f, "{}E{}", self.coefficient, self.exponent)
        }
    }
}

fn access(category: &str, reason: &str) -> AccessError {
    AccessError {
        category: category.to_string(),
        path: None,
        line: 0,
        column: 0,
        reason: reason.to_string(),
    }
}

fn all_digits(s: &str) -> bool {
    !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit())
}

fn match_integer(text: &str) -> Option<(bool, &str)> {
    let negative = text.starts_with('-');
    let digits = if negative { &text[1..] } else { text };
    if !all_digits(digits) {
        return None;
    }
    if digits.len() > 1 && digits.starts_with('0') {
        return None;
    }
    Some((negative, digits))
}

/// The exact 64-bit integer interpretation (§13.1).
pub fn interpret_int64(text: &str) -> Result<i64, AccessError> {
    let (negative, digits) =
        match_integer(text).ok_or_else(|| access("INVALID_FORMAT", "not an integer"))?;
    if digits.len() > 19 {
        return Err(access(
            "OUT_OF_RANGE",
            "integer outside the signed 64-bit range",
        ));
    }
    let mut magnitude: u64 = 0;
    for b in digits.bytes() {
        magnitude = magnitude * 10 + (b - b'0') as u64;
    }
    if negative {
        if magnitude > (i64::MAX as u64) + 1 {
            return Err(access(
                "OUT_OF_RANGE",
                "integer outside the signed 64-bit range",
            ));
        }
        if magnitude == (i64::MAX as u64) + 1 {
            return Ok(i64::MIN);
        }
        Ok(-(magnitude as i64))
    } else {
        if magnitude > i64::MAX as u64 {
            return Err(access(
                "OUT_OF_RANGE",
                "integer outside the signed 64-bit range",
            ));
        }
        Ok(magnitude as i64)
    }
}

/// The exact 32-bit integer interpretation (§13.1).
pub fn interpret_int32(text: &str) -> Result<i32, AccessError> {
    let value = interpret_int64(text)?;
    if value < i32::MIN as i64 || value > i32::MAX as i64 {
        return Err(access(
            "OUT_OF_RANGE",
            "integer outside the signed 32-bit range",
        ));
    }
    Ok(value as i32)
}

/// The normalized decimal interpretation (§13.2).
pub fn interpret_decimal(text: &str) -> Result<Decimal, AccessError> {
    let invalid = || access("INVALID_FORMAT", "not a decimal");
    let out_of_range = || {
        access(
            "OUT_OF_RANGE",
            "decimal exponent outside the supported range",
        )
    };
    let bytes = text.as_bytes();
    let n = bytes.len();
    let mut i = 0usize;
    let mut negative = false;
    if i < n && bytes[i] == b'-' {
        negative = true;
        i += 1;
    }
    let start = i;
    while i < n && bytes[i].is_ascii_digit() {
        i += 1;
    }
    let int_digits = &text[start..i];
    if int_digits.is_empty() || (int_digits.len() > 1 && int_digits.starts_with('0')) {
        return Err(invalid());
    }
    let mut frac_digits = "";
    if i < n && bytes[i] == b'.' {
        i += 1;
        let start = i;
        while i < n && bytes[i].is_ascii_digit() {
            i += 1;
        }
        frac_digits = &text[start..i];
        if frac_digits.is_empty() {
            return Err(invalid());
        }
    }
    let mut exp_negative = false;
    let mut exp_digits = "";
    let mut has_exp = false;
    if i < n && (bytes[i] == b'e' || bytes[i] == b'E') {
        has_exp = true;
        i += 1;
        if i < n && (bytes[i] == b'+' || bytes[i] == b'-') {
            exp_negative = bytes[i] == b'-';
            i += 1;
        }
        let start = i;
        while i < n && bytes[i].is_ascii_digit() {
            i += 1;
        }
        exp_digits = &text[start..i];
        if exp_digits.is_empty() {
            return Err(invalid());
        }
    }
    if i != n {
        return Err(invalid());
    }
    let mut digits = String::with_capacity(int_digits.len() + frac_digits.len());
    digits.push_str(int_digits);
    digits.push_str(frac_digits);
    let stripped_lead = digits.trim_start_matches('0');
    if stripped_lead.is_empty() {
        return Ok(Decimal {
            negative: false,
            coefficient: "0".to_string(),
            exponent: 0,
        });
    }
    let coefficient = stripped_lead.trim_end_matches('0').to_string();
    let trailing = stripped_lead.len() - coefficient.len();
    let mut exponent_value: i64 = 0;
    if has_exp {
        let significant = exp_digits.trim_start_matches('0');
        if significant.len() > 18 {
            return Err(out_of_range());
        }
        if !significant.is_empty() {
            exponent_value = significant.parse::<i64>().map_err(|_| out_of_range())?;
        }
        if exp_negative {
            exponent_value = -exponent_value;
        }
    }
    let exponent = exponent_value
        .checked_sub(frac_digits.len() as i64)
        .and_then(|v| v.checked_add(trailing as i64))
        .ok_or_else(out_of_range)?;
    if !(EXP_MIN..=EXP_MAX).contains(&exponent) {
        return Err(out_of_range());
    }
    Ok(Decimal {
        negative,
        coefficient,
        exponent,
    })
}

/// The exact boolean interpretation (§13.1).
pub fn interpret_boolean(text: &str) -> Result<bool, AccessError> {
    match text {
        "true" => Ok(true),
        "false" => Ok(false),
        _ => Err(access("INVALID_FORMAT", "not a boolean")),
    }
}
