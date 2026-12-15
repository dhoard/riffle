use crate::unicode_categories::category_of;
use std::fmt;

pub const MAX_COUNT: usize = 1000;
pub const MAX_GROUP_DEPTH: usize = 100;
pub const MAX_STATES: usize = 100000;

/// The pattern does not conform to the profile of §6 or exceeds a §14 limit.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PatternError {
    pub message: String,
}

impl fmt::Display for PatternError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.message)
    }
}
impl std::error::Error for PatternError {}

fn pattern_error(message: String) -> PatternError {
    PatternError { message }
}

fn valid_category(name: &str) -> bool {
    matches!(
        name,
        "L" | "Ll"
            | "Lm"
            | "Lo"
            | "Lt"
            | "Lu"
            | "M"
            | "Mc"
            | "Me"
            | "Mn"
            | "N"
            | "Nd"
            | "Nl"
            | "No"
            | "P"
            | "Pc"
            | "Pd"
            | "Pe"
            | "Pf"
            | "Pi"
            | "Po"
            | "Ps"
            | "S"
            | "Sc"
            | "Sk"
            | "Sm"
            | "So"
            | "Z"
            | "Zl"
            | "Zp"
            | "Zs"
            | "C"
            | "Cc"
            | "Cf"
            | "Cn"
            | "Co"
    )
}

fn category_matches(name: &str, cat: &str) -> bool {
    if name.len() == 2 {
        cat == name
    } else {
        cat.as_bytes().first().map(|&b| b as char) == name.chars().next()
    }
}

#[derive(Clone, Debug)]
pub struct CharSet {
    ranges: Vec<(u32, u32)>,
    categories: Vec<(String, bool)>,
    negated: bool,
}

impl CharSet {
    fn new() -> Self {
        CharSet {
            ranges: Vec::new(),
            categories: Vec::new(),
            negated: false,
        }
    }
    fn single(cp: u32) -> Self {
        CharSet {
            ranges: vec![(cp, cp)],
            categories: Vec::new(),
            negated: false,
        }
    }
    fn contains(&self, cp: u32) -> bool {
        let mut hit = false;
        for &(lo, hi) in &self.ranges {
            if cp >= lo && cp <= hi {
                hit = true;
                break;
            }
        }
        if !hit && !self.categories.is_empty() {
            let cat = category_of(cp);
            for (name, positive) in &self.categories {
                let inside = category_matches(name, cat);
                if inside == *positive {
                    hit = true;
                    break;
                }
            }
        }
        hit != self.negated
    }
}

fn dot_set() -> CharSet {
    CharSet {
        ranges: vec![(0x0A, 0x0A), (0x0D, 0x0D)],
        categories: Vec::new(),
        negated: true,
    }
}

enum Ast {
    Set(CharSet),
    Cat(Vec<Ast>),
    Alt(Vec<Ast>),
    Rep(Box<Ast>, usize, Option<usize>),
    Bol,
    Eol,
}

fn single_escape(ch: char) -> Option<char> {
    match ch {
        '(' => Some('('),
        ')' => Some(')'),
        '*' => Some('*'),
        '+' => Some('+'),
        '-' => Some('-'),
        '.' => Some('.'),
        '?' => Some('?'),
        '[' => Some('['),
        '\\' => Some('\\'),
        '^' => Some('^'),
        ']' => Some(']'),
        'n' => Some('\n'),
        'r' => Some('\r'),
        't' => Some('\t'),
        '{' => Some('{'),
        '|' => Some('|'),
        '}' => Some('}'),
        '$' => Some('$'),
        _ => None,
    }
}

struct PatternParser {
    text: Vec<char>,
    pos: usize,
    depth: usize,
}

impl PatternParser {
    fn peek(&self, offset: usize) -> Option<char> {
        self.text.get(self.pos + offset).copied()
    }
    fn take(&mut self) -> char {
        let ch = self.text[self.pos];
        self.pos += 1;
        ch
    }
    fn fail<T>(&self, message: &str) -> Result<T, PatternError> {
        Err(pattern_error(format!("{} at offset {}", message, self.pos)))
    }
    fn parse(&mut self) -> Result<Ast, PatternError> {
        let node = self.regexp()?;
        if self.pos != self.text.len() {
            return self.fail("unmatched ')'");
        }
        Ok(node)
    }
    fn regexp(&mut self) -> Result<Ast, PatternError> {
        let first = self.branch()?;
        let mut branches = vec![first];
        while self.peek(0) == Some('|') {
            self.take();
            branches.push(self.branch()?);
        }
        if branches.len() == 1 {
            Ok(branches.pop().unwrap())
        } else {
            Ok(Ast::Alt(branches))
        }
    }
    fn branch(&mut self) -> Result<Ast, PatternError> {
        let mut pieces = Vec::new();
        loop {
            match self.peek(0) {
                None | Some('|') | Some(')') => break,
                _ => pieces.push(self.piece()?),
            }
        }
        Ok(Ast::Cat(pieces))
    }
    fn piece(&mut self) -> Result<Ast, PatternError> {
        if let Some(ch) = self.peek(0) {
            if matches!(ch, '*' | '+' | '?' | '{') {
                return self.fail("quantifier with no preceding atom");
            }
        }
        let atom = self.atom()?;
        if let Some(ch) = self.peek(0) {
            if matches!(ch, '*' | '+' | '?' | '{') {
                let (low, high) = self.quantifier()?;
                if let Some(after) = self.peek(0) {
                    if matches!(after, '*' | '+' | '?' | '{') {
                        return self.fail("quantifier after a quantifier");
                    }
                }
                return Ok(Ast::Rep(Box::new(atom), low, high));
            }
        }
        Ok(atom)
    }
    fn quantifier(&mut self) -> Result<(usize, Option<usize>), PatternError> {
        match self.take() {
            '*' => return Ok((0, None)),
            '+' => return Ok((1, None)),
            '?' => return Ok((0, Some(1))),
            _ => {}
        }
        let low = self.count()?;
        if self.peek(0) == Some('}') {
            self.take();
            return Ok((low, Some(low)));
        }
        if self.peek(0) != Some(',') {
            return self.fail("malformed range quantifier");
        }
        self.take();
        if self.peek(0) == Some('}') {
            self.take();
            return Ok((low, None));
        }
        let high = self.count()?;
        if self.peek(0) != Some('}') {
            return self.fail("malformed range quantifier");
        }
        self.take();
        if high < low {
            return self.fail("range quantifier maximum is smaller than its minimum");
        }
        Ok((low, Some(high)))
    }
    fn count(&mut self) -> Result<usize, PatternError> {
        let start = self.pos;
        while let Some(ch) = self.peek(0) {
            if ch.is_ascii_digit() {
                self.take();
            } else {
                break;
            }
        }
        if self.pos == start {
            return self.fail("range quantifier needs a count");
        }
        let digits: String = self.text[start..self.pos].iter().collect();
        let trimmed = digits.trim_start_matches('0');
        let significant = if trimmed.is_empty() { "0" } else { trimmed };
        if significant.len() > 4 {
            return self.fail(&format!("range quantifier count exceeds {}", MAX_COUNT));
        }
        let value: usize = significant.parse().unwrap_or(MAX_COUNT + 1);
        if value > MAX_COUNT {
            return self.fail(&format!("range quantifier count exceeds {}", MAX_COUNT));
        }
        Ok(value)
    }
    fn atom(&mut self) -> Result<Ast, PatternError> {
        let ch = self.take();
        match ch {
            '(' => {
                self.depth += 1;
                if self.depth > MAX_GROUP_DEPTH {
                    return self.fail(&format!("groups nest more than {} levels", MAX_GROUP_DEPTH));
                }
                let node = self.regexp()?;
                if self.peek(0) != Some(')') {
                    return self.fail("unclosed group");
                }
                self.take();
                self.depth -= 1;
                Ok(node)
            }
            '.' => Ok(Ast::Set(dot_set())),
            '[' => Ok(Ast::Set(self.char_class()?)),
            '\\' => Ok(Ast::Set(self.escape()?)),
            '^' => Ok(Ast::Bol),
            '$' => Ok(Ast::Eol),
            ')' | '*' | '+' | '?' | ']' | '{' | '|' | '}' => {
                self.pos -= 1;
                self.fail(&format!("unescaped '{}'", ch))
            }
            _ => Ok(Ast::Set(CharSet::single(ch as u32))),
        }
    }
    fn property_escape(&mut self, positive: bool) -> Result<CharSet, PatternError> {
        if self.peek(0) != Some('{') {
            return self.fail("property escape needs braces");
        }
        self.take();
        let start = self.pos;
        while let Some(ch) = self.peek(0) {
            if ch == '}' {
                break;
            }
            self.take();
        }
        if self.peek(0) != Some('}') {
            return self.fail("unclosed property escape");
        }
        let name: String = self.text[start..self.pos].iter().collect();
        self.take();
        if !valid_category(&name) {
            return self.fail("unknown general category");
        }
        Ok(CharSet {
            ranges: Vec::new(),
            categories: vec![(name, positive)],
            negated: false,
        })
    }
    fn escape(&mut self) -> Result<CharSet, PatternError> {
        let ch = match self.peek(0) {
            None => return self.fail("backslash at end of pattern"),
            Some(c) => c,
        };
        self.take();
        if ch == 'p' || ch == 'P' {
            return self.property_escape(ch == 'p');
        }
        match single_escape(ch) {
            Some(lit) => Ok(CharSet::single(lit as u32)),
            None => {
                self.pos -= 1;
                self.fail("unsupported escape")
            }
        }
    }
    fn class_char(&mut self) -> Result<u32, PatternError> {
        let ch = match self.peek(0) {
            None => return self.fail("unclosed character class"),
            Some(c) => c,
        };
        if ch == '\\' {
            self.take();
            let nxt = match self.peek(0) {
                None => return self.fail("backslash at end of pattern"),
                Some(c) => c,
            };
            if nxt == 'p' || nxt == 'P' {
                return self.fail("a property escape cannot be a range end");
            }
            match single_escape(nxt) {
                Some(lit) => {
                    self.take();
                    return Ok(lit as u32);
                }
                None => return self.fail("unsupported escape"),
            }
        }
        if ch == ']' || ch == '[' || ch == '-' {
            return self.fail(&format!("'{}' is not a class character here", ch));
        }
        self.take();
        Ok(ch as u32)
    }
    fn cce1(&mut self, cs: &mut CharSet) -> Result<(), PatternError> {
        if self.peek(0) == Some('\\') {
            if let Some(nxt) = self.peek(1) {
                if nxt == 'p' || nxt == 'P' {
                    self.take();
                    let positive = self.take() == 'p';
                    let prop = self.property_escape(positive)?;
                    cs.categories.extend(prop.categories);
                    return Ok(());
                }
            }
        }
        let lo = self.class_char()?;
        if self.peek(0) == Some('-') {
            if let Some(nxt) = self.peek(1) {
                if nxt != ']' {
                    self.take();
                    let hi = self.class_char()?;
                    if lo > hi {
                        return self.fail("class range is reversed");
                    }
                    cs.ranges.push((lo, hi));
                    return Ok(());
                }
            }
        }
        cs.ranges.push((lo, lo));
        Ok(())
    }
    fn char_class(&mut self) -> Result<CharSet, PatternError> {
        let mut cs = CharSet::new();
        if self.peek(0) == Some('^') {
            self.take();
            cs.negated = true;
        }
        match self.peek(0) {
            None => return self.fail("empty character class"),
            Some('-') => {
                self.take();
                cs.ranges.push(('-' as u32, '-' as u32));
            }
            Some(']') => return self.fail("empty character class"),
            _ => self.cce1(&mut cs)?,
        }
        loop {
            match self.peek(0) {
                None => return self.fail("unclosed character class"),
                Some(']') => {
                    self.take();
                    break;
                }
                Some('-') => {
                    self.take();
                    if self.peek(0) != Some(']') {
                        return self.fail("'-' inside a class must be first, last, or a range");
                    }
                    self.take();
                    cs.ranges.push(('-' as u32, '-' as u32));
                    break;
                }
                _ => self.cce1(&mut cs)?,
            }
        }
        Ok(cs)
    }
}

fn ast_size(node: &Ast) -> usize {
    match node {
        Ast::Set(_) | Ast::Bol | Ast::Eol => 1,
        Ast::Cat(kids) => {
            let total: usize = kids
                .iter()
                .map(ast_size)
                .fold(0usize, |a, b| a.saturating_add(b));
            total.max(1)
        }
        Ast::Alt(kids) => {
            let total: usize = kids
                .iter()
                .map(ast_size)
                .fold(0usize, |a, b| a.saturating_add(b));
            total.saturating_add(2 * kids.len())
        }
        Ast::Rep(child, low, high) => {
            let s = ast_size(child);
            match high {
                None => low.saturating_mul(s).saturating_add(s).saturating_add(2),
                Some(h) => low
                    .saturating_mul(s)
                    .saturating_add((h - low).saturating_mul(s.saturating_add(1)))
                    .saturating_add(1),
            }
        }
    }
}

const STATE_CHAR: u8 = 0;
const STATE_SPLIT: u8 = 1;
const STATE_BOL: u8 = 2;
const STATE_EOL: u8 = 3;
const STATE_MATCH: u8 = 4;
const STATE_JUMP: u8 = 5;

const NONE: usize = usize::MAX;

#[derive(Clone, Debug)]
struct NfaState {
    kind: u8,
    set: Option<CharSet>,
    out1: usize,
    out2: usize,
}

struct NfaBuilder {
    states: Vec<NfaState>,
}

#[derive(Clone, Copy)]
struct OutSlot {
    state: usize,
    slot: u8,
}

impl NfaBuilder {
    fn state(&mut self, kind: u8, set: Option<CharSet>) -> usize {
        self.states.push(NfaState {
            kind,
            set,
            out1: NONE,
            out2: NONE,
        });
        self.states.len() - 1
    }
    fn build(&mut self, node: &Ast) -> (usize, Vec<OutSlot>) {
        match node {
            Ast::Set(cs) => {
                let s = self.state(STATE_CHAR, Some(cs.clone()));
                (s, vec![OutSlot { state: s, slot: 1 }])
            }
            Ast::Bol | Ast::Eol => {
                let kind = if matches!(node, Ast::Bol) {
                    STATE_BOL
                } else {
                    STATE_EOL
                };
                let s = self.state(kind, None);
                (s, vec![OutSlot { state: s, slot: 1 }])
            }
            Ast::Cat(kids) => {
                if kids.is_empty() {
                    let s = self.state(STATE_JUMP, None);
                    return (s, vec![OutSlot { state: s, slot: 1 }]);
                }
                let (start, mut outs) = self.build(&kids[0]);
                for child in &kids[1..] {
                    let (cstart, couts) = self.build(child);
                    self.patch(&outs, cstart);
                    outs = couts;
                }
                (start, outs)
            }
            Ast::Alt(kids) => {
                let mut frags: Vec<(usize, Vec<OutSlot>)> = Vec::new();
                for child in kids {
                    frags.push(self.build(child));
                }
                let (mut start, mut outs) = frags.pop().unwrap();
                while let Some((bstart, bouts)) = frags.pop() {
                    let split = self.state(STATE_SPLIT, None);
                    self.states[split].out1 = bstart;
                    self.states[split].out2 = start;
                    start = split;
                    let mut combined = bouts;
                    combined.extend(outs);
                    outs = combined;
                }
                (start, outs)
            }
            Ast::Rep(child, low, high) => {
                let mut start: Option<usize> = None;
                let mut outs: Vec<OutSlot> = Vec::new();
                let append = |b: &mut NfaBuilder,
                              start: &mut Option<usize>,
                              outs: &mut Vec<OutSlot>,
                              fs: usize,
                              fo: Vec<OutSlot>| {
                    match *start {
                        None => *start = Some(fs),
                        Some(_) => b.patch(outs, fs),
                    }
                    *outs = fo;
                };
                for _ in 0..*low {
                    let (fs, fo) = self.build(child);
                    append(self, &mut start, &mut outs, fs, fo);
                }
                match high {
                    None => {
                        let split = self.state(STATE_SPLIT, None);
                        let (cstart, couts) = self.build(child);
                        self.states[split].out1 = cstart;
                        self.patch(&couts, split);
                        append(
                            self,
                            &mut start,
                            &mut outs,
                            split,
                            vec![OutSlot {
                                state: split,
                                slot: 2,
                            }],
                        );
                    }
                    Some(h) => {
                        for _ in *low..*h {
                            let split = self.state(STATE_SPLIT, None);
                            let (cstart, couts) = self.build(child);
                            self.states[split].out1 = cstart;
                            let mut next = couts;
                            next.push(OutSlot {
                                state: split,
                                slot: 2,
                            });
                            append(self, &mut start, &mut outs, split, next);
                        }
                    }
                }
                match start {
                    None => {
                        let s = self.state(STATE_JUMP, None);
                        (s, vec![OutSlot { state: s, slot: 1 }])
                    }
                    Some(s) => (s, outs),
                }
            }
        }
    }
    fn patch(&mut self, outs: &[OutSlot], target: usize) {
        for o in outs {
            if o.slot == 1 {
                self.states[o.state].out1 = target;
            } else {
                self.states[o.state].out2 = target;
            }
        }
    }
}

/// A compiled I-Regexp; `full_match` matches the whole subject without backtracking.
#[derive(Clone, Debug)]
pub struct Pattern {
    pub source: String,
    states: Vec<NfaState>,
    start: usize,
}

impl Pattern {
    fn closure(
        &self,
        seeds: &[usize],
        pos: usize,
        length: usize,
        marks: &mut [u32],
        gen: u32,
    ) -> Vec<usize> {
        let mut result = Vec::new();
        let mut stack: Vec<usize> = seeds.to_vec();
        while let Some(s) = stack.pop() {
            if s == NONE || marks[s] == gen {
                continue;
            }
            marks[s] = gen;
            let st = &self.states[s];
            match st.kind {
                STATE_SPLIT => {
                    stack.push(st.out2);
                    stack.push(st.out1);
                }
                STATE_JUMP => stack.push(st.out1),
                STATE_BOL => {
                    if pos == 0 {
                        stack.push(st.out1);
                    }
                }
                STATE_EOL => {
                    if pos == length {
                        stack.push(st.out1);
                    }
                }
                _ => result.push(s),
            }
        }
        result
    }

    /// Tests whether the whole subject matches the pattern.
    pub fn full_match(&self, subject: &str) -> bool {
        let chars: Vec<char> = subject.chars().collect();
        let length = chars.len();
        let mut marks = vec![0u32; self.states.len()];
        let mut gen: u32 = 1;
        let mut current = self.closure(&[self.start], 0, length, &mut marks, gen);
        let mut pos = 0usize;
        for ch in chars {
            if current.is_empty() {
                return false;
            }
            let cp = ch as u32;
            let mut next = Vec::new();
            for &s in &current {
                let st = &self.states[s];
                if st.kind == STATE_CHAR {
                    if let Some(cs) = &st.set {
                        if cs.contains(cp) {
                            next.push(st.out1);
                        }
                    }
                }
            }
            pos += 1;
            gen = gen.wrapping_add(1);
            current = self.closure(&next, pos, length, &mut marks, gen);
        }
        current.iter().any(|&s| self.states[s].kind == STATE_MATCH)
    }
}

/// Validates and compiles a pattern against the strict profile.
pub fn compile_pattern(source: &str) -> Result<Pattern, PatternError> {
    let mut parser = PatternParser {
        text: source.chars().collect(),
        pos: 0,
        depth: 0,
    };
    let ast = parser.parse()?;
    if ast_size(&ast) > MAX_STATES {
        return Err(pattern_error(format!(
            "pattern needs more than {} matcher states",
            MAX_STATES
        )));
    }
    let mut builder = NfaBuilder { states: Vec::new() };
    let (start, outs) = builder.build(&ast);
    let match_state = builder.state(STATE_MATCH, None);
    builder.patch(&outs, match_state);
    Ok(Pattern {
        source: source.to_string(),
        states: builder.states,
        start,
    })
}
