package riffle

import (
	"math"
	"strconv"
	"strings"
)

const (
	ExpMin = -2147483647
	ExpMax = 2147483648
)

// Decimal is a normalized exact decimal: (-1)^Negative * coefficient * 10^Exponent (§13.2).
// Zero is Decimal{Negative: false, Coefficient: "0", Exponent: 0}.
type Decimal struct {
	Negative    bool
	Coefficient string
	Exponent    int64
}

func decimalFromInt(value int64) Decimal {
	if value == 0 {
		return Decimal{Coefficient: "0"}
	}
	neg := value < 0
	digits := strconv.FormatInt(value, 10)
	if neg {
		digits = digits[1:]
	}
	stripped := strings.TrimRight(digits, "0")
	return Decimal{Negative: neg, Coefficient: stripped, Exponent: int64(len(digits) - len(stripped))}
}

// IsZero reports whether the decimal is zero.
func (d Decimal) IsZero() bool { return d.Coefficient == "0" }

// Key returns a comparable canonical key.
func (d Decimal) Key() string {
	if d.Negative {
		return "-" + d.Coefficient + "E" + strconv.FormatInt(d.Exponent, 10)
	}
	return d.Coefficient + "E" + strconv.FormatInt(d.Exponent, 10)
}

// String renders the normalized <coefficient>E<exponent> form.
func (d Decimal) String() string {
	if d.Negative {
		return "-" + d.Coefficient + "E" + strconv.FormatInt(d.Exponent, 10)
	}
	return d.Coefficient + "E" + strconv.FormatInt(d.Exponent, 10)
}

// CompareDecimals compares two decimals mathematically: -1, 0, or 1.
func CompareDecimals(a, b Decimal) int {
	sa, sb := 0, 0
	if !a.IsZero() {
		if a.Negative {
			sa = -1
		} else {
			sa = 1
		}
	}
	if !b.IsZero() {
		if b.Negative {
			sb = -1
		} else {
			sb = 1
		}
	}
	if sa != sb {
		if sa < sb {
			return -1
		}
		return 1
	}
	if sa == 0 {
		return 0
	}
	adjA := int64(len(a.Coefficient)) + a.Exponent
	adjB := int64(len(b.Coefficient)) + b.Exponent
	/* #nosec G115 -- lengths are bounded by memory */
	if adjA != adjB {
		if adjA < adjB {
			return sign(sa, -1)
		}
		return sign(sa, 1)
	}
	width := len(a.Coefficient)
	if len(b.Coefficient) > width {
		width = len(b.Coefficient)
	}
	ca := a.Coefficient + strings.Repeat("0", width-len(a.Coefficient))
	cb := b.Coefficient + strings.Repeat("0", width-len(b.Coefficient))
	if ca == cb {
		return 0
	}
	if ca < cb {
		return sign(sa, -1)
	}
	return sign(sa, 1)
}

func sign(s, mag int) int {
	if s > 0 {
		return mag
	}
	return -mag
}

func allDigits(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

func matchInteger(text string) (bool, string, bool) {
	negative := strings.HasPrefix(text, "-")
	digits := text
	if negative {
		digits = text[1:]
	}
	if !allDigits(digits) {
		return false, "", false
	}
	if len(digits) > 1 && digits[0] == '0' {
		return false, "", false
	}
	return negative, digits, true
}

// InterpretInt64 applies the exact 64-bit integer interpretation (§13.1).
func InterpretInt64(text string) (int64, error) {
	negative, digits, ok := matchInteger(text)
	if !ok {
		return 0, &AccessError{Category: "INVALID_FORMAT", Reason: "not an integer"}
	}
	if len(digits) > 19 {
		return 0, &AccessError{Category: "OUT_OF_RANGE", Reason: "integer outside the signed 64-bit range"}
	}
	var magnitude uint64
	for i := 0; i < len(digits); i++ {
		magnitude = magnitude*10 + uint64(digits[i]-'0')
	}
	if negative {
		if magnitude > uint64(math.MaxInt64)+1 {
			return 0, &AccessError{Category: "OUT_OF_RANGE", Reason: "integer outside the signed 64-bit range"}
		}
		if magnitude == uint64(math.MaxInt64)+1 {
			return math.MinInt64, nil
		}
		return -int64(magnitude), nil
	}
	if magnitude > uint64(math.MaxInt64) {
		return 0, &AccessError{Category: "OUT_OF_RANGE", Reason: "integer outside the signed 64-bit range"}
	}
	return int64(magnitude), nil
}

// InterpretInt32 applies the exact 32-bit integer interpretation (§13.1).
func InterpretInt32(text string) (int32, error) {
	value, err := InterpretInt64(text)
	if err != nil {
		return 0, err
	}
	if value < -(1<<31) || value > 1<<31-1 {
		return 0, &AccessError{Category: "OUT_OF_RANGE", Reason: "integer outside the signed 32-bit range"}
	}
	return int32(value), nil
}

// InterpretDecimal applies the normalized decimal interpretation (§13.2).
func InterpretDecimal(text string) (Decimal, error) {
	invalid := func() (Decimal, error) {
		return Decimal{}, &AccessError{Category: "INVALID_FORMAT", Reason: "not a decimal"}
	}
	outOfRange := func() (Decimal, error) {
		return Decimal{}, &AccessError{Category: "OUT_OF_RANGE", Reason: "decimal exponent outside the supported range"}
	}
	n := len(text)
	i := 0
	negative := false
	if i < n && text[i] == '-' {
		negative = true
		i++
	}
	start := i
	for i < n && text[i] >= '0' && text[i] <= '9' {
		i++
	}
	intDigits := text[start:i]
	if intDigits == "" || (len(intDigits) > 1 && intDigits[0] == '0') {
		return invalid()
	}
	fracDigits := ""
	if i < n && text[i] == '.' {
		i++
		start = i
		for i < n && text[i] >= '0' && text[i] <= '9' {
			i++
		}
		fracDigits = text[start:i]
		if fracDigits == "" {
			return invalid()
		}
	}
	expNegative := false
	expDigits := ""
	hasExp := false
	if i < n && (text[i] == 'e' || text[i] == 'E') {
		hasExp = true
		i++
		if i < n && (text[i] == '+' || text[i] == '-') {
			expNegative = text[i] == '-'
			i++
		}
		start = i
		for i < n && text[i] >= '0' && text[i] <= '9' {
			i++
		}
		expDigits = text[start:i]
		if expDigits == "" {
			return invalid()
		}
	}
	if i != n {
		return invalid()
	}
	digits := intDigits + fracDigits
	strippedLead := strings.TrimLeft(digits, "0")
	if strippedLead == "" {
		return Decimal{Coefficient: "0"}, nil
	}
	coefficient := strings.TrimRight(strippedLead, "0")
	trailing := len(strippedLead) - len(coefficient)
	var exponentValue int64
	if hasExp {
		significant := strings.TrimLeft(expDigits, "0")
		if len(significant) > 18 {
			return outOfRange()
		}
		if significant != "" {
			v, err := strconv.ParseInt(significant, 10, 64)
			if err != nil {
				return outOfRange()
			}
			exponentValue = v
		}
		if expNegative {
			exponentValue = -exponentValue
		}
	}
	exponent := exponentValue - int64(len(fracDigits)) + int64(trailing)
	if exponent < ExpMin || exponent > ExpMax {
		return outOfRange()
	}
	return Decimal{Negative: negative, Coefficient: coefficient, Exponent: exponent}, nil
}

// InterpretBoolean applies the exact boolean interpretation (§13.1).
func InterpretBoolean(text string) (bool, error) {
	if text == "true" {
		return true, nil
	}
	if text == "false" {
		return false, nil
	}
	return false, &AccessError{Category: "INVALID_FORMAT", Reason: "not a boolean"}
}

// Typed accessors. They refuse null or missing values rather than returning zero values.

func requireString(v Value) (string, error) {
	if v.kind != KindString {
		return "", &AccessError{Category: "WRONG_KIND", Path: v.path, Line: v.line, Column: v.column, Reason: "a string was requested but the value is a " + v.kind.String()}
	}
	return v.str, nil
}

func rewrapAccess(err error, v Value) error {
	if ae, ok := err.(*AccessError); ok {
		return &AccessError{Category: ae.Category, Path: v.path, Line: v.line, Column: v.column, Reason: ae.Reason}
	}
	return err
}

// AsString returns the text of a string value.
func (v Value) AsString() (string, error) { return requireString(v) }

// AsInt64 interprets a string value as a 64-bit integer.
func (v Value) AsInt64() (int64, error) {
	text, err := requireString(v)
	if err != nil {
		return 0, err
	}
	n, err := InterpretInt64(text)
	if err != nil {
		return 0, rewrapAccess(err, v)
	}
	return n, nil
}

// AsInt32 interprets a string value as a 32-bit integer.
func (v Value) AsInt32() (int32, error) {
	text, err := requireString(v)
	if err != nil {
		return 0, err
	}
	n, err := InterpretInt32(text)
	if err != nil {
		return 0, rewrapAccess(err, v)
	}
	return n, nil
}

// AsDecimal interprets a string value as a normalized exact decimal.
func (v Value) AsDecimal() (Decimal, error) {
	text, err := requireString(v)
	if err != nil {
		return Decimal{}, err
	}
	d, err := InterpretDecimal(text)
	if err != nil {
		return Decimal{}, rewrapAccess(err, v)
	}
	return d, nil
}

// AsBoolean interprets a string value as a boolean.
func (v Value) AsBoolean() (bool, error) {
	text, err := requireString(v)
	if err != nil {
		return false, err
	}
	b, err := InterpretBoolean(text)
	if err != nil {
		return false, rewrapAccess(err, v)
	}
	return b, nil
}

// AsNull requires explicit null.
func (v Value) AsNull() error {
	if v.kind != KindNull {
		return &AccessError{Category: "WRONG_KIND", Path: v.path, Line: v.line, Column: v.column, Reason: "null was requested but the value is a " + v.kind.String()}
	}
	return nil
}

// AsMap requires a map.
func (v Value) AsMap() (Value, error) {
	if v.kind != KindMap {
		return Value{}, &AccessError{Category: "WRONG_KIND", Path: v.path, Line: v.line, Column: v.column, Reason: "a map was requested but the value is a " + v.kind.String()}
	}
	return v, nil
}

// AsArray requires an array.
func (v Value) AsArray() (Value, error) {
	if v.kind != KindArray {
		return Value{}, &AccessError{Category: "WRONG_KIND", Path: v.path, Line: v.line, Column: v.column, Reason: "an array was requested but the value is a " + v.kind.String()}
	}
	return v, nil
}

// IsNull reports whether a value is explicit null.
func IsNull(v Value) bool { return v.kind == KindNull }
