//// A round-tripping TOML parser and writer.
////
//// Tomlet parses TOML into an opaque `Document`, preserves comments and
//// formatting during round-trips, and provides checked helpers for common
//// reads and edits.

import gleam/bit_array
import gleam/bool
import gleam/dynamic
import gleam/dynamic/decode as dynamic_decode
import gleam/float
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/set.{type Set}
import gleam/string
import tomlet/ast
import tomlet/key as key_utils
import tomlet/parser
import tomlet/path
import william

/// A parsed TOML document.
///
/// Documents are opaque so Tomlet can preserve round-trip invariants while the
/// internal syntax tree changes.
pub opaque type Document {
  Document(
    root: ast.Table,
    trailing_trivia: String,
    line_ending: LineEnding,
    original_source: Option(String),
  )
}

type LineEnding {
  Lf
  Crlf
}

/// Errors that can occur while parsing TOML input.
///
/// Variants are part of the stable public API. Adding, removing, or renaming a
/// variant is treated as a breaking change.
pub type ParseError {
  /// Raw bytes could not be decoded as valid TOML text.
  InvalidEncoding

  /// TOML syntax was invalid at a byte offset.
  InvalidSyntax(kind: SyntaxErrorKind, offset: Int)

  /// A key was defined more than once.
  DuplicateKey(key: List(String), offset: Int)
}

/// Errors that can occur while parsing TOML and decoding it with a dynamic decoder.
pub type DecodeError {
  /// The input could not be parsed as TOML.
  DecodeParseError(ParseError)

  /// The input parsed successfully, but the supplied decoder did not match the data.
  DecodeDynamicError(List(dynamic_decode.DecodeError))
}

/// Stable categories for TOML syntax errors.
///
/// Variants are part of the stable public API. Adding, removing, or renaming a
/// variant is treated as a breaking change.
pub type SyntaxErrorKind {
  /// A TOML value was expected.
  ExpectedValue

  /// A TOML key was expected.
  ExpectedKey

  /// A table header, such as `[table]` or `[[array.table]]`, was expected.
  ExpectedTableHeader

  /// TOML syntax was invalid, but the parser does not expose a narrower stable category.
  ///
  /// This catches syntax errors that do not have a narrower stable category.
  InvalidToml
}

/// Errors that can occur while reading typed values from a document.
///
/// Variants are part of the stable public API. Adding, removing, or renaming a
/// variant is treated as a breaking change.
pub type GetError {
  /// No value exists at the requested key path.
  KeyNotFound(key: List(String))

  /// A value exists at the requested key path, but it has a different TOML type.
  WrongType(key: List(String), expected: ExpectedType)
}

/// TOML value kinds used in typed read errors.
///
/// Variants are part of the stable public API. Adding, removing, or renaming a
/// variant is treated as a breaking change.
pub type ExpectedType {
  ExpectedString
  ExpectedInt
  ExpectedBool
  ExpectedFloat
  ExpectedDate
  ExpectedTime
  ExpectedDateTime
}

/// A TOML value without internal formatting trivia.
///
/// Variants are part of the stable public API. Adding, removing, or renaming a
/// variant is treated as a breaking change.
///
/// The table-shaped variants (`InlineTableValue`, `StandardTableValue`,
/// `ArrayOfTablesValue`) expose their entries as an ordered association list of
/// `#(key_path, value)` pairs and will remain shaped that way. The key path is
/// the dotted path relative to the table, e.g. `["pkg", "name"]` for an entry
/// written as `pkg.name = ...` inside an inline table.
pub type Value {
  /// The decoded string contents, without TOML quotes or escape syntax.
  StringValue(String)
  IntValue(Int)
  FloatValue(Float)
  SpecialFloatValue(SpecialFloat)
  BoolValue(Bool)
  DateValue(Date)
  TimeValue(Time)
  DateTimeValue(DateTime)
  ArrayValue(List(Value))
  InlineTableValue(List(#(List(String), Value)))
  StandardTableValue(List(#(List(String), Value)))
  ArrayOfTablesValue(List(List(#(List(String), Value))))
}

/// A TOML local date value.
///
/// Opaque so structured accessors can be added in a later release without
/// breaking existing code. Use `date_to_string` to read the original lexical
/// form (e.g. `"1979-05-27"`).
pub opaque type Date {
  Date(text: String)
}

/// A TOML local time value.
///
/// Opaque so structured accessors can be added in a later release without
/// breaking existing code. Use `time_to_string` to read the original lexical
/// form (e.g. `"07:32:00"`).
pub opaque type Time {
  Time(text: String)
}

/// A TOML date-time value.
///
/// Opaque so structured accessors can be added in a later release without
/// breaking existing code. Use `datetime_to_string` to read the original
/// lexical form (e.g. `"1979-05-27T07:32:00Z"`).
pub opaque type DateTime {
  DateTime(text: String)
}

/// Errors that can occur while constructing typed values from raw text.
///
/// Variants are part of the stable public API. Adding, removing, or renaming a
/// variant is treated as a breaking change.
pub type FormatError {
  /// The text is not a valid TOML local date literal (`YYYY-MM-DD`).
  InvalidDate(text: String)

  /// The text is not a valid TOML local time literal (`HH:MM:SS[.fraction]`).
  InvalidTime(text: String)

  /// The text is not a valid TOML date-time literal.
  InvalidDateTime(text: String)
}

/// Construct a `Date` from its TOML lexical form (e.g. `"1979-05-27"`).
///
/// ```gleam
/// let assert Ok(date) = tomlet.date_from_string("1979-05-27")
/// let assert Ok(doc) = tomlet.set_date(tomlet.new(), ["released"], date)
/// tomlet.to_string(doc)
/// // -> "released = 1979-05-27\n"
/// ```
pub fn date_from_string(text: String) -> Result(Date, FormatError) {
  use <- bool.guard(
    when: !parser.date_repr_is_valid(text),
    return: Error(InvalidDate(text)),
  )
  Ok(Date(text))
}

/// Construct a `Time` from its TOML lexical form (e.g. `"07:32:00"`).
///
/// ```gleam
/// let assert Ok(time) = tomlet.time_from_string("07:32:00")
/// let assert Ok(doc) = tomlet.set_time(tomlet.new(), ["alarm"], time)
/// tomlet.to_string(doc)
/// // -> "alarm = 07:32:00\n"
/// ```
pub fn time_from_string(text: String) -> Result(Time, FormatError) {
  use <- bool.guard(
    when: !parser.time_repr_is_valid(text),
    return: Error(InvalidTime(text)),
  )
  Ok(Time(text))
}

/// Construct a `DateTime` from its TOML lexical form
/// (e.g. `"1979-05-27T07:32:00Z"`).
///
/// ```gleam
/// let assert Ok(datetime) =
///   tomlet.datetime_from_string("1979-05-27T07:32:00Z")
/// let assert Ok(doc) =
///   tomlet.set_datetime(tomlet.new(), ["published"], datetime)
/// tomlet.to_string(doc)
/// // -> "published = 1979-05-27T07:32:00Z\n"
/// ```
pub fn datetime_from_string(text: String) -> Result(DateTime, FormatError) {
  use <- bool.guard(
    when: !parser.datetime_repr_is_valid(text),
    return: Error(InvalidDateTime(text)),
  )
  Ok(DateTime(text))
}

/// Return the original lexical form of a TOML date value.
pub fn date_to_string(date: Date) -> String {
  date.text
}

/// Return the original lexical form of a TOML time value.
pub fn time_to_string(time: Time) -> String {
  time.text
}

/// Return the original lexical form of a TOML date-time value.
pub fn datetime_to_string(datetime: DateTime) -> String {
  datetime.text
}

/// A TOML special floating-point value.
///
/// Variants are part of the stable public API. Adding, removing, or renaming a
/// variant is treated as a breaking change.
///
/// ```gleam
/// let assert Ok(doc) = tomlet.parse("limit = inf\n")
/// let assert Ok(tomlet.SpecialFloatValue(tomlet.PositiveInfinity)) =
///   tomlet.get(doc, ["limit"])
/// ```
pub type SpecialFloat {
  PositiveInfinity
  NegativeInfinity
  NotANumber
}

/// Errors that can occur while editing a document.
///
/// Variants are part of the stable public API. Adding, removing, or renaming a
/// variant is treated as a breaking change.
pub type EditError {
  /// Edit paths must contain at least one key segment.
  EmptyKeyPath

  /// A key segment cannot be emitted as TOML.
  InvalidKeySegment(segment: String)

  /// Comments must be a single line.
  InvalidCommentText

  /// The edit requires an existing key, but no value exists at that key path.
  MissingEditKey(key: List(String))

  /// Inserting the key would conflict with an existing scalar, table, or array
  /// of tables.
  KeyConflict(key: List(String))

  /// Retained for compatibility. The `set_*` helpers now support insertion
  /// inside inline tables and no longer return this error.
  InlineTableInsertUnsupported(key: List(String))

  /// The supplied value cannot be represented in the requested edit context.
  InvalidValue
}

/// Create an empty TOML document.
///
/// Equivalent to `parse("")` for downstream callers; the only observable
/// difference is that `parse("")` initially round-trips to `""` even after the
/// document is modified, while the document returned by `new` always emits its
/// current content.
pub fn new() -> Document {
  Document(
    root: ast.Table(entries: [], header: None),
    trailing_trivia: "",
    line_ending: Lf,
    original_source: None,
  )
}

/// The TOML language version to parse against.
pub type TomlVersion {
  Toml10
  Toml11
}

/// Parse TOML 1.1 text into a document. Use `parse_with(input, Toml10)` for
/// strict TOML 1.0 parsing that rejects 1.1-only syntax.
///
/// Successful parses return an opaque `Document` that preserves comments,
/// formatting trivia, key order, and the original line ending style for
/// round-tripping. Invalid text returns `ParseError`, including byte offsets for
/// syntax and duplicate-key diagnostics.
pub fn parse(input: String) -> Result(Document, ParseError) {
  parse_string_with(input, Toml11)
}

/// Parse TOML text against the given language version.
pub fn parse_with(
  input: String,
  version: TomlVersion,
) -> Result(Document, ParseError) {
  parse_string_with(input, version)
}

/// Parse TOML 1.1 text into decoder-friendly dynamic data.
///
/// Tables and inline tables become property maps, arrays and arrays of tables
/// become dynamic lists, scalar values become their matching dynamic scalar, and
/// date/time values keep their TOML lexical form as strings.
pub fn parse_dynamic(input: String) -> Result(dynamic.Dynamic, ParseError) {
  parse_dynamic_with(input, Toml11)
}

/// Parse TOML text against the given language version into decoder-friendly
/// dynamic data.
pub fn parse_dynamic_with(
  input: String,
  version: TomlVersion,
) -> Result(dynamic.Dynamic, ParseError) {
  use doc <- result.try(parse_with(input, version))
  Ok(to_dynamic(doc))
}

/// Parse TOML 1.1 text and run a dynamic decoder against it.
///
/// This is a convenience wrapper around `parse_dynamic` and
/// `gleam/dynamic/decode.run`.
pub fn decode(
  input: String,
  decoder: dynamic_decode.Decoder(a),
) -> Result(a, DecodeError) {
  use data <- result.try(
    parse_dynamic(input) |> result.map_error(DecodeParseError),
  )
  dynamic_decode.run(data, decoder)
  |> result.map_error(DecodeDynamicError)
}

/// Parse TOML text against the given language version and run a dynamic decoder
/// against it.
pub fn decode_with(
  input: String,
  version: TomlVersion,
  decoder: dynamic_decode.Decoder(a),
) -> Result(a, DecodeError) {
  use data <- result.try(
    parse_dynamic_with(input, version)
    |> result.map_error(DecodeParseError),
  )
  dynamic_decode.run(data, decoder)
  |> result.map_error(DecodeDynamicError)
}

/// Parse a standalone TOML value literal.
///
/// The returned value uses Tomlet's stable public `Value` variants. Trailing
/// non-comment syntax is rejected rather than ignored.
///
/// ```gleam
/// tomlet.parse_value("\"tomato\"")
/// // -> Ok(tomlet.StringValue("tomato"))
///
/// tomlet.parse_value("[8000, 8001]")
/// // -> Ok(tomlet.ArrayValue([tomlet.IntValue(8000), tomlet.IntValue(8001)]))
/// ```
pub fn parse_value(input: String) -> Result(Value, ParseError) {
  let key = "__tomlet_value__"
  let prefix = key <> " = "
  let source = prefix <> input <> "\n"
  case parse_string_with(source, Toml11) {
    Ok(doc) ->
      case get(doc, [key]) {
        Ok(value) -> Ok(value)
        Error(_) -> Error(InvalidSyntax(InvalidToml, 0))
      }
    Error(error) ->
      Error(parse_value_error(error, bit_array.byte_size(<<prefix:utf8>>)))
  }
}

fn parse_value_error(error: ParseError, prefix_size: Int) -> ParseError {
  case error {
    InvalidEncoding -> InvalidEncoding
    InvalidSyntax(kind, offset) ->
      InvalidSyntax(kind, value_offset(offset, prefix_size))
    DuplicateKey(_, offset) ->
      InvalidSyntax(InvalidToml, value_offset(offset, prefix_size))
  }
}

fn value_offset(offset: Int, prefix_size: Int) -> Int {
  use <- bool.guard(when: offset < prefix_size, return: 0)
  offset - prefix_size
}

/// Parse TOML bytes into a document.
///
/// This validates UTF-8 input and accepts a UTF-8 byte order mark only at the
/// start of the input.
///
/// ```gleam
/// let assert Ok(doc) = tomlet.parse_bytes(<<"answer = 42\n":utf8>>)
/// let assert Ok(answer) = tomlet.get_int(doc, ["answer"])
///
/// tomlet.parse_bytes(<<110, 97, 109, 101, 32, 61, 32, 255, 10>>)
/// // -> Error(tomlet.InvalidEncoding)
/// ```
pub fn parse_bytes(input: BitArray) -> Result(Document, ParseError) {
  parse_bytes_versioned(input, Toml11)
}

/// Parse TOML bytes against the given language version.
pub fn parse_bytes_with(
  input: BitArray,
  version: TomlVersion,
) -> Result(Document, ParseError) {
  parse_bytes_versioned(input, version)
}

fn parse_bytes_versioned(
  input: BitArray,
  version: TomlVersion,
) -> Result(Document, ParseError) {
  // Strip a single leading UTF-8 BOM (0xEF 0xBB 0xBF). Pattern matching on the
  // bytes avoids slice/length arithmetic and a fallback that could otherwise
  // misreport a leading BOM as an embedded one.
  let input_without_initial_bom = case input {
    <<239, 187, 191, rest:bits>> -> rest
    _ -> input
  }

  case bit_array_contains_utf8_bom(input_without_initial_bom) {
    True -> Error(InvalidEncoding)
    False ->
      case bit_array.to_string(input_without_initial_bom) {
        Ok(decoded) -> parse_string_with(decoded, version)
        Error(_) -> Error(InvalidEncoding)
      }
  }
}

/// A one-based source position.
///
/// Positions are opaque so Tomlet can add more source-location details later
/// without changing the public constructor shape. Use `position_line` and
/// `position_column` to inspect one.
pub opaque type Position {
  Position(line: Int, column: Int)
}

/// Convert a byte offset into a one-based line and column.
///
/// Offsets beyond the end of the input return the position just after the last
/// character. CRLF is treated as a single line break.
///
/// ```gleam
/// let input = "name = \n"
/// case tomlet.parse(input) {
///   Error(tomlet.InvalidSyntax(_, offset)) -> {
///     let position = tomlet.line_column(input, offset)
///     let line = tomlet.position_line(position)
///     let column = tomlet.position_column(position)
///     // Show line and column in your application's diagnostic.
///   }
///   _ -> Nil
/// }
/// ```
pub fn line_column(input: String, offset: Int) -> Position {
  let #(line, column) =
    line_column_loop(string.to_utf_codepoints(input), offset, 0, 1, 1)
  Position(line: line, column: column)
}

/// Return the one-based line number for a source position.
pub fn position_line(position: Position) -> Int {
  position.line
}

/// Return the one-based column number for a source position.
pub fn position_column(position: Position) -> Int {
  position.column
}

fn line_column_loop(
  codepoints: List(UtfCodepoint),
  target: Int,
  current: Int,
  line: Int,
  column: Int,
) -> #(Int, Int) {
  case current >= target, codepoints {
    True, _ -> #(line, column)
    False, [] -> #(line, column)
    False, [first, second, ..rest] -> {
      case
        string.utf_codepoint_to_int(first),
        string.utf_codepoint_to_int(second)
      {
        13, 10 -> line_column_loop(rest, target, current + 2, line + 1, 1)
        _, _ ->
          line_column_next(
            [first, second, ..rest],
            target,
            current,
            line,
            column,
          )
      }
    }
    False, remaining ->
      line_column_next(remaining, target, current, line, column)
  }
}

fn line_column_next(
  codepoints: List(UtfCodepoint),
  target: Int,
  current: Int,
  line: Int,
  column: Int,
) -> #(Int, Int) {
  case codepoints {
    [] -> #(line, column)
    [codepoint, ..rest] -> {
      case string.utf_codepoint_to_int(codepoint) {
        10 -> line_column_loop(rest, target, current + 1, line + 1, 1)
        13 -> line_column_loop(rest, target, current + 1, line + 1, 1)
        _ -> {
          let width = bit_array.byte_size(<<codepoint:utf8_codepoint>>)
          line_column_loop(rest, target, current + width, line, column + 1)
        }
      }
    }
  }
}

fn bit_array_contains_utf8_bom(input: BitArray) -> Bool {
  case input {
    <<>> -> False
    <<239, 187, 191, _rest:bits>> -> True
    <<_, rest:bits>> -> bit_array_contains_utf8_bom(rest)
    _ -> False
  }
}

fn parse_string_with(
  input: String,
  version: TomlVersion,
) -> Result(Document, ParseError) {
  let line_ending = case string.contains(input, "\r\n") {
    True -> Crlf
    False -> Lf
  }
  let input_without_initial_bom = case string.to_graphemes(input) {
    ["\u{FEFF}", ..rest] -> string.concat(rest)
    _ -> input
  }

  case string.contains(input_without_initial_bom, "\u{FEFF}") {
    True -> Error(InvalidEncoding)
    False -> {
      // Parsed AST source_text is LF-only; CRLF is tracked separately on Document.
      let normalized = string.replace(input_without_initial_bom, "\r\n", "\n")

      case parser.parse(normalized, to_parser_version(version)) {
        Ok(root) ->
          Ok(Document(
            root: root,
            trailing_trivia: "",
            line_ending: line_ending,
            original_source: Some(input),
          ))
        Error(parser.Unexpected(_got, expected, offset)) ->
          Error(InvalidSyntax(
            syntax_error_kind(expected),
            normalized_offset_to_original(input, offset),
          ))
        Error(parser.KeyAlreadyInUse(key, offset)) ->
          Error(DuplicateKey(key, normalized_offset_to_original(input, offset)))
      }
    }
  }
}

fn to_parser_version(version: TomlVersion) -> parser.Version {
  case version {
    Toml10 -> parser.Toml10
    Toml11 -> parser.Toml11
  }
}

fn normalized_offset_to_original(input: String, target: Int) -> Int {
  normalized_offset_to_original_loop(
    string.to_utf_codepoints(input),
    target,
    0,
    0,
    True,
  )
}

fn normalized_offset_to_original_loop(
  codepoints: List(UtfCodepoint),
  target: Int,
  normalized: Int,
  original: Int,
  at_start: Bool,
) -> Int {
  case normalized >= target, codepoints {
    True, _ -> original
    False, [] -> original
    False, [first, second, ..rest] -> {
      case
        string.utf_codepoint_to_int(first),
        string.utf_codepoint_to_int(second),
        at_start
      {
        65_279, _, True ->
          normalized_offset_to_original_loop(
            [second, ..rest],
            target,
            normalized,
            original + 3,
            False,
          )
        13, 10, _ ->
          normalized_offset_to_original_loop(
            rest,
            target,
            normalized + 1,
            original + 2,
            False,
          )
        _, _, _ ->
          normalized_offset_to_original_next(
            [first, second, ..rest],
            target,
            normalized,
            original,
          )
      }
    }
    False, remaining ->
      normalized_offset_to_original_next(
        remaining,
        target,
        normalized,
        original,
      )
  }
}

fn normalized_offset_to_original_next(
  codepoints: List(UtfCodepoint),
  target: Int,
  normalized: Int,
  original: Int,
) -> Int {
  case codepoints {
    [] -> original
    [codepoint, ..rest] -> {
      let width = bit_array.byte_size(<<codepoint:utf8_codepoint>>)
      normalized_offset_to_original_loop(
        rest,
        target,
        normalized + width,
        original + width,
        False,
      )
    }
  }
}

fn syntax_error_kind(expected: parser.ExpectedTokenKind) -> SyntaxErrorKind {
  case expected {
    parser.ExpectedValue -> ExpectedValue
    parser.ExpectedKey -> ExpectedKey
    parser.ExpectedTableHeader -> ExpectedTableHeader
    parser.ExpectedSyntax -> InvalidToml
  }
}

/// Emit a document as TOML text.
///
/// Unedited parsed documents round-trip to their original source text.
pub fn to_string(doc: Document) -> String {
  case doc.original_source {
    Some(source) -> source
    None -> {
      let output = emit_table(doc.root) <> doc.trailing_trivia
      case doc.line_ending {
        Lf -> output
        // Safe because every stored source_text fragment was normalized to LF.
        Crlf -> string.replace(output, each: "\n", with: "\r\n")
      }
    }
  }
}

/// Convert a parsed document to decoder-friendly dynamic data.
///
/// The dynamic shape is intentionally JSON-like: tables are property maps,
/// arrays are lists, dates/times are strings, and special floats are represented
/// by their TOML literals (`"inf"`, `"-inf"`, and `"nan"`).
pub fn to_dynamic(doc: Document) -> dynamic.Dynamic {
  root_dynamic_entries(doc)
  |> dynamic.properties
}

// Replace the document's root and clear the cached original source so the next
// `to_string` re-emits from the (now-edited) AST. Every edit must produce its
// result through this helper; relying on each mutator to remember to clear the
// cache by hand risks silently emitting the pre-edit text.
fn with_root(doc: Document, root: ast.Table) -> Document {
  Document(..doc, root: root, original_source: None)
}

/// Read a TOML value at a key path.
///
/// Use `get` instead of the typed `get_*` helpers when you need to inspect
/// arrays, inline tables, standard tables, arrays of tables, or special floats.
/// Reading a parent table keeps nested arrays of tables as `ArrayOfTablesValue`.
/// Each record includes its own fields and subtables, including empty tables.
///
/// Path segments that name an array or array of tables can be followed by a
/// non-negative decimal index to descend into it, e.g.
/// `get(doc, ["packages", "0", "name"])`. For a typed read of an indexed path,
/// compose with the `as_*` converters: `get(doc, path) |> result.try(as_string)`.
///
/// ```gleam
/// let assert Ok(doc) =
///   tomlet.parse("package = { name = \"tomato\", downloads = 42 }\n")
/// let assert Ok(value) = tomlet.get(doc, ["package"])
/// // -> tomlet.InlineTableValue([
/// //   #(["name"], tomlet.StringValue("tomato")),
/// //   #(["downloads"], tomlet.IntValue(42)),
/// // ])
/// ```
pub fn get(doc: Document, key: List(String)) -> Result(Value, GetError) {
  case get_value(doc, key) {
    Ok(value) -> Ok(public_value(value))
    // A missing scalar/value falls through to a table lookup, then to indexed
    // descent (e.g. `["packages", "0", "name"]`); any other error is surfaced
    // rather than masked as "not found".
    Error(KeyNotFound(_)) ->
      case get_table_value(doc, key) {
        Ok(value) -> Ok(value)
        Error(KeyNotFound(_)) -> get_indexed(doc, key)
        Error(error) -> Error(error)
      }
    Error(error) -> Error(error)
  }
}

// Resolve a key path that descends into arrays or arrays of tables by index
// (e.g. `["packages", "0", "name"]`). The longest prefix that resolves to a
// value via `get` is found, then the remaining segments are walked with
// `value_get`, which shares the same index rules. Returns `KeyNotFound` with
// the full key when no split resolves.
fn get_indexed(doc: Document, key: List(String)) -> Result(Value, GetError) {
  get_indexed_loop(doc, key, list.length(key) - 1)
}

fn get_indexed_loop(
  doc: Document,
  key: List(String),
  split: Int,
) -> Result(Value, GetError) {
  use <- bool.guard(when: split < 1, return: Error(KeyNotFound(key)))
  get(doc, list.take(key, split))
  |> result.try(value_get(_, list.drop(key, split)))
  |> result.lazy_or(fn() { get_indexed_loop(doc, key, split - 1) })
}

/// Read a TOML string value at a key path.
///
/// Basic strings return decoded escapes. Multiline strings omit the initial
/// newline, and multiline basic strings also omit line continuations.
/// Literal strings keep backslashes as literal text.
pub fn get_string(
  doc: Document,
  key: List(String),
) -> Result(String, GetError) {
  case get_value(doc, key) {
    Ok(ast.String(value, _, _)) -> Ok(value)
    Ok(_) -> Error(WrongType(key, ExpectedString))
    Error(error) -> Error(error)
  }
}

/// Read a TOML integer value at a key path.
pub fn get_int(doc: Document, key: List(String)) -> Result(Int, GetError) {
  case get_value(doc, key) {
    Ok(ast.Int(value, _)) -> Ok(value)
    Ok(_) -> Error(WrongType(key, ExpectedInt))
    Error(error) -> Error(error)
  }
}

/// Read a TOML boolean value at a key path.
pub fn get_bool(doc: Document, key: List(String)) -> Result(Bool, GetError) {
  case get_value(doc, key) {
    Ok(ast.Bool(value, _)) -> Ok(value)
    Ok(_) -> Error(WrongType(key, ExpectedBool))
    Error(error) -> Error(error)
  }
}

/// Read a TOML float value at a key path.
///
/// Special floats (`inf`, `-inf`, `nan`) are not returned here; reading one
/// yields `WrongType`. Use `get` and match on `SpecialFloatValue` for those.
pub fn get_float(doc: Document, key: List(String)) -> Result(Float, GetError) {
  case get_value(doc, key) {
    Ok(ast.Float(value, _)) -> Ok(value)
    Ok(_) -> Error(WrongType(key, ExpectedFloat))
    Error(error) -> Error(error)
  }
}

/// Read a TOML local date value at a key path.
pub fn get_date(doc: Document, key: List(String)) -> Result(Date, GetError) {
  case get_value(doc, key) {
    Ok(ast.Date(source_text)) -> Ok(Date(source_text))
    Ok(_) -> Error(WrongType(key, ExpectedDate))
    Error(error) -> Error(error)
  }
}

/// Read a TOML local time value at a key path.
pub fn get_time(doc: Document, key: List(String)) -> Result(Time, GetError) {
  case get_value(doc, key) {
    Ok(ast.Time(source_text)) -> Ok(Time(source_text))
    Ok(_) -> Error(WrongType(key, ExpectedTime))
    Error(error) -> Error(error)
  }
}

/// Read a TOML date-time value at a key path.
pub fn get_datetime(
  doc: Document,
  key: List(String),
) -> Result(DateTime, GetError) {
  case get_value(doc, key) {
    Ok(ast.DateTime(source_text)) -> Ok(DateTime(source_text))
    Ok(_) -> Error(WrongType(key, ExpectedDateTime))
    Error(error) -> Error(error)
  }
}

/// Return the top-level keys of the table at a key path, in source order.
///
/// Works on standard tables (`[table]`) and inline tables (`{ ... }`).
/// Dotted keys and subtables collapse to their first segment, so
/// `a.b` and `[t.sub]` both contribute a single `"a"` / `"sub"` key, and
/// duplicates are removed while preserving first-occurrence order.
///
/// A missing path yields `KeyNotFound`. A path that resolves to a non-table
/// value (including an array of tables) yields `WrongType`. The
/// `ExpectedType` reported for the non-table case is a placeholder until a
/// dedicated `ExpectedTable` variant is introduced (see issue #28); match on
/// the `WrongType` constructor rather than the specific `ExpectedType`.
///
/// ```gleam
/// let assert Ok(doc) =
///   tomlet.parse("[dependencies]\ngleam_stdlib = \">= 0.40.0\"\n")
/// tomlet.table_keys(doc, ["dependencies"])
/// // -> Ok(["gleam_stdlib"])
/// ```
pub fn table_keys(
  doc: Document,
  path: List(String),
) -> Result(List(String), GetError) {
  case get(doc, path) {
    Ok(StandardTableValue(entries)) -> Ok(top_level_keys(entries))
    Ok(InlineTableValue(entries)) -> Ok(top_level_keys(entries))
    Ok(_) -> Error(WrongType(path, ExpectedString))
    Error(error) -> Error(error)
  }
}

// Collect the first segment of each entry key, preserving source order and
// removing duplicates introduced by dotted keys or subtables.
fn top_level_keys(entries: List(#(List(String), Value))) -> List(String) {
  entries
  |> list.filter_map(fn(entry) {
    case entry.0 {
      [first, ..] -> Ok(first)
      [] -> Error(Nil)
    }
  })
  |> list.unique
}

/// Read a string from a `Value`.
///
/// Mirrors `get_string`, but operates on a `Value` already obtained via `get`,
/// so nested data can be decoded without re-walking from the document root. On
/// a type mismatch the error carries an empty key path, since a bare `Value`
/// has no path context.
pub fn as_string(value: Value) -> Result(String, GetError) {
  case value {
    StringValue(text) -> Ok(text)
    _ -> Error(WrongType([], ExpectedString))
  }
}

/// Read an integer from a `Value`. See `as_string` for the error convention.
pub fn as_int(value: Value) -> Result(Int, GetError) {
  case value {
    IntValue(number) -> Ok(number)
    _ -> Error(WrongType([], ExpectedInt))
  }
}

/// Read a boolean from a `Value`. See `as_string` for the error convention.
pub fn as_bool(value: Value) -> Result(Bool, GetError) {
  case value {
    BoolValue(boolean) -> Ok(boolean)
    _ -> Error(WrongType([], ExpectedBool))
  }
}

/// Read a float from a `Value`. See `as_string` for the error convention.
///
/// Special floats (`inf`, `-inf`, `nan`) are not returned here; reading one
/// yields `WrongType`. Match on `SpecialFloatValue` for those.
pub fn as_float(value: Value) -> Result(Float, GetError) {
  case value {
    FloatValue(number) -> Ok(number)
    _ -> Error(WrongType([], ExpectedFloat))
  }
}

/// Read a local date from a `Value`. See `as_string` for the error convention.
pub fn as_date(value: Value) -> Result(Date, GetError) {
  case value {
    DateValue(date) -> Ok(date)
    _ -> Error(WrongType([], ExpectedDate))
  }
}

/// Read a local time from a `Value`. See `as_string` for the error convention.
pub fn as_time(value: Value) -> Result(Time, GetError) {
  case value {
    TimeValue(time) -> Ok(time)
    _ -> Error(WrongType([], ExpectedTime))
  }
}

/// Read a date-time from a `Value`. See `as_string` for the error convention.
pub fn as_datetime(value: Value) -> Result(DateTime, GetError) {
  case value {
    DateTimeValue(datetime) -> Ok(datetime)
    _ -> Error(WrongType([], ExpectedDateTime))
  }
}

/// Decode a dynamic string into a TOML local date.
pub fn date_decoder() -> dynamic_decode.Decoder(Date) {
  dynamic_decode.string
  |> dynamic_decode.then(fn(text) {
    case date_from_string(text) {
      Ok(date) -> dynamic_decode.success(date)
      Error(error) -> failed_date_decoder(error)
    }
  })
}

/// Decode a dynamic string into a TOML local time.
pub fn time_decoder() -> dynamic_decode.Decoder(Time) {
  dynamic_decode.string
  |> dynamic_decode.then(fn(text) {
    case time_from_string(text) {
      Ok(time) -> dynamic_decode.success(time)
      Error(error) -> failed_time_decoder(error)
    }
  })
}

/// Decode a dynamic string into a TOML date-time.
pub fn datetime_decoder() -> dynamic_decode.Decoder(DateTime) {
  dynamic_decode.string
  |> dynamic_decode.then(fn(text) {
    case datetime_from_string(text) {
      Ok(datetime) -> dynamic_decode.success(datetime)
      Error(error) -> failed_datetime_decoder(error)
    }
  })
}

fn failed_date_decoder(_error: FormatError) -> dynamic_decode.Decoder(Date) {
  dynamic_decode.failure(Date(""), expected: "Date")
}

fn failed_time_decoder(_error: FormatError) -> dynamic_decode.Decoder(Time) {
  dynamic_decode.failure(Time(""), expected: "Time")
}

fn failed_datetime_decoder(
  _error: FormatError,
) -> dynamic_decode.Decoder(DateTime) {
  dynamic_decode.failure(DateTime(""), expected: "DateTime")
}

/// Descend into a `Value` by key path without returning to the document root.
///
/// Table-shaped values are descended by key; arrays and arrays of tables are
/// descended by a non-negative decimal index (e.g. `"0"`). An empty path
/// returns the value unchanged. A missing key, a non-numeric or out-of-range
/// index, or descent into a scalar all yield `KeyNotFound`.
///
/// ```gleam
/// let assert Ok(doc) =
///   tomlet.parse("[[packages]]\nname = \"gleam_stdlib\"\n")
/// let assert Ok(packages) = tomlet.get(doc, ["packages"])
/// tomlet.value_get(packages, ["0", "name"])
/// // -> Ok(tomlet.StringValue("gleam_stdlib"))
/// ```
pub fn value_get(value: Value, key: List(String)) -> Result(Value, GetError) {
  case key, value {
    [], _ -> Ok(value)
    [head, ..rest], InlineTableValue(entries) ->
      value_get_table(entries, head, rest, key)
    [head, ..rest], StandardTableValue(entries) ->
      value_get_table(entries, head, rest, key)
    [head, ..rest], ArrayValue(items) -> value_get_index(items, head, rest, key)
    [head, ..rest], ArrayOfTablesValue(tables) ->
      value_get_index(list.map(tables, StandardTableValue), head, rest, key)
    _, _ -> Error(KeyNotFound(key))
  }
}

fn value_get_table(
  entries: List(#(List(String), Value)),
  head: String,
  rest: List(String),
  key: List(String),
) -> Result(Value, GetError) {
  let matched =
    list.filter_map(entries, fn(entry) {
      let #(entry_key, entry_value) = entry
      case entry_key {
        [first, ..tail] if first == head -> Ok(#(tail, entry_value))
        _ -> Error(Nil)
      }
    })
  case matched, rest {
    [], _ -> Error(KeyNotFound(key))
    [#([], inner)], [] -> Ok(inner)
    [#([], inner)], _ -> value_get(inner, rest)
    _, [] -> Ok(StandardTableValue(matched))
    _, _ -> value_get(StandardTableValue(matched), rest)
  }
}

fn value_get_index(
  items: List(Value),
  index_text: String,
  rest: List(String),
  key: List(String),
) -> Result(Value, GetError) {
  case int.parse(index_text) {
    Ok(index) if index >= 0 ->
      case items |> list.drop(index) |> list.first {
        Ok(item) -> value_get(item, rest)
        Error(Nil) -> Error(KeyNotFound(key))
      }
    _ -> Error(KeyNotFound(key))
  }
}

fn get_value(doc: Document, key: List(String)) -> Result(ast.Value, GetError) {
  path.get(doc.root, key)
  |> result.replace_error(KeyNotFound(key))
}

fn get_table_value(
  doc: Document,
  key: List(String),
) -> Result(Value, GetError) {
  case key {
    [] -> Error(KeyNotFound(key))
    _ -> {
      let Document(root: ast.Table(entries: entries, ..), ..) = doc
      let #(table_entries, found) =
        collect_table_entries(entries, [], key, False, [])
      case found {
        True -> Ok(StandardTableValue(table_entries))
        False -> Error(KeyNotFound(key))
      }
    }
  }
}

fn public_value(value: ast.Value) -> Value {
  case value {
    ast.Int(value, source_text: _) -> IntValue(value)
    ast.Float(value, source_text: _) -> FloatValue(value)
    ast.SpecialFloat(value, source_text: _) ->
      SpecialFloatValue(public_special_float(value))
    ast.Bool(value, source_text: _) -> BoolValue(value)
    ast.String(value, style: _, source_text: _) -> StringValue(value)
    ast.Date(source_text) -> DateValue(Date(source_text))
    ast.Time(source_text) -> TimeValue(Time(source_text))
    ast.DateTime(source_text) -> DateTimeValue(DateTime(source_text))
    ast.Array(items, ..) -> ArrayValue(list.map(items, public_array_item))
    ast.InlineTable(entries, source_text: _) ->
      InlineTableValue(list.map(entries, public_inline_table_entry))
    ast.ArrayOfTables(items) ->
      ArrayOfTablesValue(list.map(items, public_table_entries))
  }
}

fn public_special_float(value: ast.SpecialFloat) -> SpecialFloat {
  case value {
    ast.PositiveInfinity -> PositiveInfinity
    ast.NegativeInfinity -> NegativeInfinity
    ast.NotANumber -> NotANumber
  }
}

fn public_array_item(item: ast.ArrayItem) -> Value {
  let ast.ArrayItem(leading: _, value: value, trailing: _) = item
  public_value(value)
}

fn public_inline_table_entry(
  entry: ast.InlineTableEntry,
) -> #(List(String), Value) {
  let ast.InlineTableEntry(leading: _, key: key, value: value, trailing: _) =
    entry
  #(key_to_strings(key), public_value(value))
}

fn public_table_entries(table: ast.Table) -> List(#(List(String), Value)) {
  let ast.Table(entries: entries, header: _) = table
  let #(table_entries, _) = collect_table_entries(entries, [], [], True, [])
  table_entries
}

fn dynamic_value(value: Value) -> dynamic.Dynamic {
  case value {
    StringValue(text) -> dynamic.string(text)
    IntValue(number) -> dynamic.int(number)
    FloatValue(number) -> dynamic.float(number)
    SpecialFloatValue(special) ->
      dynamic.string(special_float_to_string(special))
    BoolValue(boolean) -> dynamic.bool(boolean)
    DateValue(date) -> dynamic.string(date_to_string(date))
    TimeValue(time) -> dynamic.string(time_to_string(time))
    DateTimeValue(datetime) -> dynamic.string(datetime_to_string(datetime))
    ArrayValue(items) -> dynamic.list(list.map(items, dynamic_value))
    InlineTableValue(entries) -> dynamic_table(entries)
    StandardTableValue(entries) -> dynamic_table(entries)
    ArrayOfTablesValue(tables) -> dynamic.list(list.map(tables, dynamic_table))
  }
}

fn dynamic_table(entries: List(#(List(String), Value))) -> dynamic.Dynamic {
  entries
  |> dynamic_table_entries
  |> dynamic.properties
}

fn dynamic_table_entries(
  entries: List(#(List(String), Value)),
) -> List(#(dynamic.Dynamic, dynamic.Dynamic)) {
  entries
  |> top_level_keys
  |> list.map(fn(key) {
    #(dynamic.string(key), dynamic_table_entry_value(entries, key))
  })
}

fn dynamic_table_entry_value(
  entries: List(#(List(String), Value)),
  key: String,
) -> dynamic.Dynamic {
  let matching =
    entries
    |> list.filter_map(fn(entry) {
      case entry {
        #([first, ..rest], value) if first == key -> Ok(#(rest, value))
        _ -> Error(Nil)
      }
    })
  case matching {
    [#([], value)] -> dynamic_value(value)
    _ -> dynamic_table(matching)
  }
}

fn special_float_to_string(value: SpecialFloat) -> String {
  case value {
    PositiveInfinity -> "inf"
    NegativeInfinity -> "-inf"
    NotANumber -> "nan"
  }
}

fn root_dynamic_entries(
  doc: Document,
) -> List(#(dynamic.Dynamic, dynamic.Dynamic)) {
  let Document(root: ast.Table(entries: entries, ..), ..) = doc

  entries
  |> root_top_level_keys([], [])
  |> list.map(fn(key) {
    let dynamic_value = case get(doc, [key]) {
      Ok(value) -> dynamic_value(value)
      Error(KeyNotFound(_)) -> dynamic_table([])
      Error(WrongType(_, _)) -> dynamic_table([])
    }
    #(dynamic.string(key), dynamic_value)
  })
}

fn root_top_level_keys(
  entries: List(ast.Entry),
  active_table: List(String),
  collected: List(String),
) -> List(String) {
  case entries {
    [] -> list.reverse(collected)
    [entry, ..rest] -> {
      let next_active_table = case entry {
        ast.TableHeader(header) -> header_key(header)
        _ -> active_table
      }
      let maybe_key = case entry {
        ast.KeyValue(key: key, ..) ->
          active_table
          |> list.append(key_to_strings(key))
          |> list.first
        ast.TableHeader(header) -> header_key(header) |> list.first
        _ -> Error(Nil)
      }
      let next_collected = case maybe_key {
        Ok(key) -> prepend_unique(collected, key)
        Error(Nil) -> collected
      }
      root_top_level_keys(rest, next_active_table, next_collected)
    }
  }
}

fn prepend_unique(items: List(String), item: String) -> List(String) {
  use <- bool.guard(when: list.contains(items, item), return: items)
  [item, ..items]
}

fn collect_table_entries(
  entries: List(ast.Entry),
  active_table: List(String),
  target: List(String),
  found: Bool,
  collected: List(#(List(String), Value)),
) -> #(List(#(List(String), Value)), Bool) {
  case entries {
    [] -> #(finish_table_entries(collected), found)
    [ast.TableHeader(header), ..rest] -> {
      let key = header_key(header)
      case key_utils.starts_with(key, target) && key != target, header.kind {
        True, ast.ArrayOfTablesHeader -> {
          let #(tables, other) = path.take_array_tables(header, rest)
          collect_table_entries(other, active_table, target, True, [
            #(
              list.drop(key, list.length(target)),
              public_value(ast.ArrayOfTables(tables)),
            ),
            ..collected
          ])
        }
        True, ast.StandardTable ->
          collect_table_entries(rest, key, target, True, [
            #(list.drop(key, list.length(target)), StandardTableValue([])),
            ..collected
          ])
        False, _ ->
          collect_table_entries(
            rest,
            key,
            target,
            found || key == target,
            collected,
          )
      }
    }
    [ast.KeyValue(key: key, value: value, ..), ..rest] -> {
      let full_key = list.append(active_table, key_to_strings(key))
      case key_utils.starts_with(full_key, target) && full_key != target {
        True ->
          collect_table_entries(rest, active_table, target, True, [
            #(list.drop(full_key, list.length(target)), public_value(value)),
            ..collected
          ])
        False ->
          collect_table_entries(rest, active_table, target, found, collected)
      }
    }
    [_, ..rest] ->
      collect_table_entries(rest, active_table, target, found, collected)
  }
}

// Keep a header as a value only if it has no fields, including fields declared
// before the header. Populated standard tables already have dotted entries.
fn finish_table_entries(
  reversed: List(#(List(String), Value)),
) -> List(#(List(String), Value)) {
  let entries = list.reverse(reversed)
  use <- bool.guard(
    when: !list.any(entries, fn(entry) { entry.1 == StandardTableValue([]) }),
    return: entries,
  )
  let parents =
    list.fold(entries, set.new(), fn(parents, entry) {
      add_parent_paths(parents, list.reverse(entry.0))
    })
  list.filter(entries, fn(entry) {
    entry.1 != StandardTableValue([])
    || !set.contains(parents, list.reverse(entry.0))
  })
}

fn add_parent_paths(
  parents: Set(List(String)),
  reversed: List(String),
) -> Set(List(String)) {
  case reversed {
    [_, ..parent] if parent != [] -> {
      use <- bool.guard(when: set.contains(parents, parent), return: parents)
      add_parent_paths(set.insert(parents, parent), parent)
    }
    _ -> parents
  }
}

/// Set a TOML string value at a key path.
///
/// Existing values are replaced in place. Missing keys are inserted, creating a
/// table header when needed. Inside an inline table, missing keys stay inline;
/// missing parents use dotted keys. Blocking values return `KeyConflict`.
/// Inline-table comments are preserved. Paths through arrays of tables return
/// `KeyConflict`; these setters do not support selecting a record to edit.
///
/// ```gleam
/// let assert Ok(doc) =
///   tomlet.set_string(tomlet.new(), ["package", "name"], "tomlet")
/// tomlet.to_string(doc)
/// // -> "
/// // [package]
/// // name = \"tomlet\"
/// // "
/// ```
pub fn set_string(
  doc: Document,
  key: List(String),
  value: String,
) -> Result(Document, EditError) {
  set_value(
    doc,
    key,
    ast.String(value, ast.BasicString, basic_string_repr(value)),
  )
}

/// Set a TOML integer value at a key path.
///
/// Existing values are replaced in place. Missing keys are inserted, creating a
/// table header when needed. Inline-table insertion follows `set_string`.
pub fn set_int(
  doc: Document,
  key: List(String),
  value: Int,
) -> Result(Document, EditError) {
  set_value(doc, key, ast.Int(value, int.to_string(value)))
}

/// Set a TOML boolean value at a key path.
///
/// Existing values are replaced in place. Missing keys are inserted, creating a
/// table header when needed. Inline-table insertion follows `set_string`.
pub fn set_bool(
  doc: Document,
  key: List(String),
  value: Bool,
) -> Result(Document, EditError) {
  let repr = case value {
    True -> "true"
    False -> "false"
  }
  set_value(doc, key, ast.Bool(value, repr))
}

/// Set a TOML float value at a key path.
///
/// Existing values are replaced in place. Missing keys are inserted, creating a
/// table header when needed. Inline-table insertion follows `set_string`.
pub fn set_float(
  doc: Document,
  key: List(String),
  value: Float,
) -> Result(Document, EditError) {
  set_value(doc, key, ast.Float(value, float.to_string(value)))
}

/// Set a TOML local date value at a key path.
///
/// Existing values are replaced in place. Missing keys are inserted, creating a
/// table header when needed. Inline-table insertion follows `set_string`.
pub fn set_date(
  doc: Document,
  key: List(String),
  value: Date,
) -> Result(Document, EditError) {
  set_value(doc, key, ast.Date(value.text))
}

/// Set a TOML local time value at a key path.
///
/// Existing values are replaced in place. Missing keys are inserted, creating a
/// table header when needed. Inline-table insertion follows `set_string`.
pub fn set_time(
  doc: Document,
  key: List(String),
  value: Time,
) -> Result(Document, EditError) {
  set_value(doc, key, ast.Time(value.text))
}

/// Set a TOML date-time value at a key path.
///
/// Existing values are replaced in place. Missing keys are inserted, creating a
/// table header when needed. Inline-table insertion follows `set_string`.
pub fn set_datetime(
  doc: Document,
  key: List(String),
  value: DateTime,
) -> Result(Document, EditError) {
  set_value(doc, key, ast.DateTime(value.text))
}

/// Set a TOML array value at a key path.
///
/// New arrays use a flow-style representation (`[a, b, c]`). Missing keys are
/// inserted, creating a table header when needed. Inline-table insertion follows
/// `set_string`. Setting an existing array to the same semantic values leaves
/// the document unchanged.
///
/// Changed arrays retain source text and attached comments for unchanged items.
/// Equal items are matched once each, in their original order. Same-line
/// comments belong to the preceding item; separate-line comments before an item
/// belong to that item. Removing or replacing an item removes its attached
/// comments. Standalone comments before the closing bracket are retained.
///
/// `StandardTableValue` and `ArrayOfTablesValue` items are rejected with
/// `InvalidValue`; use `set_inline_table` or `append_array_of_tables` for
/// table-shaped values.
///
/// ```gleam
/// let assert Ok(doc) =
///   tomlet.set_array(tomlet.new(), ["ports"], [
///     tomlet.IntValue(8000),
///     tomlet.IntValue(8001),
///   ])
/// tomlet.to_string(doc)
/// // -> "ports = [8000, 8001]\n"
/// ```
pub fn set_array(
  doc: Document,
  key: List(String),
  items: List(Value),
) -> Result(Document, EditError) {
  use _ <- result.try(validate_values(items))
  use _ <- result.try(validate_edit_key(key))
  case path.get(doc.root, key) {
    Ok(ast.Array(original, source, closing)) -> {
      use <- bool.guard(
        when: list.map(original, public_array_item) == items,
        return: Ok(doc),
      )
      let multiline = string.contains(source, "\n")
      let indentation = array_indentation(original)
      use updated <- result.try(
        retain_array_items(items, original, multiline, indentation, []),
      )
      let source = emit_preserved_array(updated, closing, multiline)
      set_value(doc, key, ast.Array(updated, source, closing))
    }
    Ok(_) | Error(Nil) -> {
      use updated <- result.try(list.try_map(items, value_to_array_item))
      set_value(
        doc,
        key,
        ast.Array(updated, emit_array_items(updated), ast.Trivia("")),
      )
    }
  }
}

fn array_indentation(items: List(ast.ArrayItem)) -> String {
  items
  |> list.find_map(fn(item) {
    let ast.ArrayItem(leading: ast.Trivia(leading), ..) = item
    case string.contains(leading, "\n") {
      True -> leading |> string.split("\n") |> list.last
      False -> Error(Nil)
    }
  })
  |> result.unwrap("  ")
}

fn retain_array_items(
  items: List(Value),
  original: List(ast.ArrayItem),
  multiline: Bool,
  indentation: String,
  retained: List(ast.ArrayItem),
) -> Result(List(ast.ArrayItem), EditError) {
  case items {
    [] -> Ok(list.reverse(retained))
    [value, ..rest] -> {
      let #(matched, remaining) = take_matching_array_item(original, value, [])
      let item = case matched {
        Ok(item) -> Ok(item)
        Error(Nil) -> value_to_array_item(value)
      }
      // Keep recursion outside callbacks so JavaScript can compile it as a loop.
      case item {
        Error(error) -> Error(error)
        Ok(item) -> {
          // nolint: deep_nesting
          let item = case multiline, item.leading {
            True, ast.Trivia("") ->
              ast.ArrayItem(..item, leading: ast.Trivia("\n" <> indentation))
            _, _ -> item
          }
          retain_array_items(rest, remaining, multiline, indentation, [
            item,
            ..retained
          ])
        }
      }
    }
  }
}

fn take_matching_array_item(
  items: List(ast.ArrayItem),
  value: Value,
  skipped: List(ast.ArrayItem),
) -> #(Result(ast.ArrayItem, Nil), List(ast.ArrayItem)) {
  case items {
    [] -> #(Error(Nil), list.reverse(skipped))
    [item, ..rest] ->
      case public_array_item(item) == value {
        True -> #(
          Ok(item),
          list.fold(skipped, rest, fn(remaining, skipped_item) {
            [skipped_item, ..remaining]
          }),
        )
        False -> take_matching_array_item(rest, value, [item, ..skipped])
      }
  }
}

fn emit_preserved_array(
  items: List(ast.ArrayItem),
  closing: ast.Trivia,
  multiline: Bool,
) -> String {
  case multiline {
    False -> emit_array_items(items)
    True -> {
      let body =
        items
        |> list.map(fn(item) {
          let ast.ArrayItem(leading, value, trailing) = item
          let leading = emit_trivia(leading)
          let leading = case string.starts_with(leading, "\n") {
            True -> leading
            False -> "\n" <> leading
          }
          leading <> emit_value(value) <> "," <> emit_trivia(trailing)
        })
        |> string.concat
      let closing = emit_trivia(closing)
      let closing = case string.starts_with(closing, "\n") {
        True -> closing
        False -> "\n" <> closing
      }
      "[" <> body <> closing <> "]"
    }
  }
}

/// Set a TOML inline table value at a key path.
///
/// Entries are emitted in order using a default flow-style representation
/// (`{ a = 1, b = 2 }`). Each entry's key path is rendered as a dotted key
/// when it contains more than one segment. Existing values are replaced in
/// place. Missing keys are inserted, creating a table header when needed.
/// Inline-table insertion follows `set_string`.
///
/// Entry values that are `StandardTableValue` or `ArrayOfTablesValue` are
/// rejected with `InvalidValue`; nest an `InlineTableValue` instead.
///
/// ```gleam
/// let assert Ok(doc) =
///   tomlet.set_inline_table(tomlet.new(), ["pkg"], [
///     #(["name"], tomlet.StringValue("tomato")),
///     #(["meta", "downloads"], tomlet.IntValue(42)),
///   ])
/// tomlet.to_string(doc)
/// // -> "pkg = { name = \"tomato\", meta.downloads = 42 }\n"
/// ```
pub fn set_inline_table(
  doc: Document,
  key: List(String),
  entries: List(#(List(String), Value)),
) -> Result(Document, EditError) {
  case validate_table_entries(entries) {
    Error(error) -> Error(error)
    Ok(Nil) -> {
      use ast_entries <- result.try(list.try_map(entries, value_to_inline_entry))
      set_value(
        doc,
        key,
        ast.InlineTable(ast_entries, emit_inline_table(ast_entries)),
      )
    }
  }
}

/// Append a new table to an array of tables at a key path.
///
/// A `[[key]]` header is appended to the document followed by the supplied
/// entries. Works whether or not an array of tables already exists at the key
/// path; if no array of tables exists yet, a new one is created.
///
/// ```gleam
/// let assert Ok(doc) =
///   tomlet.append_array_of_tables(tomlet.new(), ["packages"], [
///     #(["name"], tomlet.StringValue("tomato")),
///   ])
/// tomlet.to_string(doc)
/// // -> "
/// // [[packages]]
/// // name = \"tomato\"
/// // "
/// ```
pub fn append_array_of_tables(
  doc: Document,
  key: List(String),
  entries: List(#(List(String), Value)),
) -> Result(Document, EditError) {
  use _ <- result.try(validate_edit_key(key))
  use _ <- result.try(validate_table_entries(entries))
  let Document(root: ast.Table(entries: doc_entries, header: header), ..) = doc
  use <- bool.guard(
    when: array_of_tables_key_conflicts(doc_entries, [], False, key),
    return: Error(KeyConflict(key)),
  )
  use table_entries <- result.try(
    list.try_map(entries, fn(entry) {
      let #(path, value) = entry
      use ast_value <- result.try(value_to_ast(value))
      Ok(ast.KeyValue(
        leading: ast.Trivia(""),
        key: key_from_strings(path),
        value: ast_value,
        trailing: ast.Trivia("\n"),
      ))
    }),
  )
  let new_entries =
    list.append(
      [
        ast.TableHeader(ast.Header(
          key: key_from_strings(key),
          kind: ast.ArrayOfTablesHeader,
          trivia: ast.Trivia(""),
        )),
      ],
      table_entries,
    )
  Ok(with_root(
    doc,
    ast.Table(entries: list.append(doc_entries, new_entries), header: header),
  ))
}

// Convert a public `Value` into its AST form.
//
// Structural table values cannot be written through the array/inline-table
// surface, so they are rejected here with `InvalidValue` rather than silently
// flattened. This is the single source of truth for that rule; `validate_value`
// enforces it earlier so callers get the error before any AST is built.
fn value_to_ast(value: Value) -> Result(ast.Value, EditError) {
  case value {
    StringValue(s) -> Ok(ast.String(s, ast.BasicString, basic_string_repr(s)))
    IntValue(i) -> Ok(ast.Int(i, int.to_string(i)))
    FloatValue(f) -> Ok(ast.Float(f, float.to_string(f)))
    SpecialFloatValue(s) -> {
      let #(internal, source_text) = case s {
        PositiveInfinity -> #(ast.PositiveInfinity, "inf")
        NegativeInfinity -> #(ast.NegativeInfinity, "-inf")
        NotANumber -> #(ast.NotANumber, "nan")
      }
      Ok(ast.SpecialFloat(internal, source_text))
    }
    BoolValue(b) -> {
      let repr = case b {
        True -> "true"
        False -> "false"
      }
      Ok(ast.Bool(b, repr))
    }
    DateValue(d) -> Ok(ast.Date(d.text))
    TimeValue(t) -> Ok(ast.Time(t.text))
    DateTimeValue(d) -> Ok(ast.DateTime(d.text))
    ArrayValue(items) -> {
      use ast_items <- result.try(list.try_map(items, value_to_array_item))
      Ok(ast.Array(ast_items, emit_array_items(ast_items), ast.Trivia("")))
    }
    InlineTableValue(entries) -> {
      use ast_entries <- result.try(list.try_map(entries, value_to_inline_entry))
      Ok(ast.InlineTable(ast_entries, emit_inline_table(ast_entries)))
    }
    StandardTableValue(_) | ArrayOfTablesValue(_) -> Error(InvalidValue)
  }
}

fn value_to_array_item(value: Value) -> Result(ast.ArrayItem, EditError) {
  use ast_value <- result.try(value_to_ast(value))
  Ok(ast.ArrayItem(
    leading: ast.Trivia(""),
    value: ast_value,
    trailing: ast.Trivia(""),
  ))
}

fn validate_values(values: List(Value)) -> Result(Nil, EditError) {
  case values {
    [] -> Ok(Nil)
    [value, ..rest] ->
      case validate_value(value) {
        Error(error) -> Error(error)
        Ok(Nil) -> validate_values(rest)
      }
  }
}

fn validate_value(value: Value) -> Result(Nil, EditError) {
  case value {
    StringValue(_)
    | IntValue(_)
    | FloatValue(_)
    | SpecialFloatValue(_)
    | BoolValue(_)
    | DateValue(_)
    | TimeValue(_)
    | DateTimeValue(_) -> Ok(Nil)
    ArrayValue(items) -> validate_values(items)
    InlineTableValue(entries) -> validate_table_entries(entries)
    StandardTableValue(_) | ArrayOfTablesValue(_) -> Error(InvalidValue)
  }
}

fn value_to_inline_entry(
  entry: #(List(String), Value),
) -> Result(ast.InlineTableEntry, EditError) {
  let #(path, value) = entry
  use ast_value <- result.try(value_to_ast(value))
  Ok(ast.InlineTableEntry(
    leading: ast.Trivia(""),
    key: key_from_strings(path),
    value: ast_value,
    trailing: ast.Trivia(""),
  ))
}

fn emit_array_items(items: List(ast.ArrayItem)) -> String {
  case items {
    [] -> "[]"
    _ ->
      "["
      <> {
        items
        |> list.map(fn(item) {
          let ast.ArrayItem(leading: _, value: value, trailing: _) = item
          emit_value(value)
        })
        |> string.join(with: ", ")
      }
      <> "]"
  }
}

fn validate_table_entries(
  entries: List(#(List(String), Value)),
) -> Result(Nil, EditError) {
  validate_table_entries_loop(entries, [])
}

fn validate_table_entries_loop(
  entries: List(#(List(String), Value)),
  seen: List(List(String)),
) -> Result(Nil, EditError) {
  case entries {
    [] -> Ok(Nil)
    [#(path, value), ..rest] ->
      case validate_edit_key(path) {
        Error(error) -> Error(error)
        Ok(Nil) ->
          case table_entry_conflicts(seen, path) {
            True -> Error(KeyConflict(path))
            False ->
              case validate_value(value) {
                Error(error) -> Error(error)
                Ok(Nil) -> validate_table_entries_loop(rest, [path, ..seen])
              }
          }
      }
  }
}

fn table_entry_conflicts(seen: List(List(String)), path: List(String)) -> Bool {
  case seen {
    [] -> False
    [existing, ..rest] ->
      key_path_conflicts(existing, path) || table_entry_conflicts(rest, path)
  }
}

fn entry_conflicts_with_target(
  entry: ast.Entry,
  active_table: List(String),
  in_array_of_tables: Bool,
  target: List(String),
) -> Bool {
  case entry {
    ast.TableHeader(ast.Header(key: key, kind: ast.StandardTable, trivia: _)) ->
      key_to_strings(key) == target
    ast.TableHeader(ast.Header(
      key: key,
      kind: ast.ArrayOfTablesHeader,
      trivia: _,
    )) -> {
      let header_key = key_to_strings(key)
      // Appending to an existing array of tables at the same path is the
      // intended behavior; only flag prefix-overlapping AoT headers as
      // conflicts.
      header_key != target && key_path_conflicts(header_key, target)
    }
    ast.KeyValue(key: key, ..) ->
      case in_array_of_tables {
        // KeyValues inside an AoT instance are scoped to that instance
        // and do not conflict with root-level paths.
        True -> False
        False -> {
          let full_key = list.append(active_table, key_to_strings(key))
          key_path_conflicts(full_key, target)
        }
      }
    _ -> False
  }
}

fn array_of_tables_key_conflicts(
  entries: List(ast.Entry),
  active_table: List(String),
  in_array_of_tables: Bool,
  target: List(String),
) -> Bool {
  case entries {
    [] -> False
    [entry, ..rest] -> {
      let #(next_active_table, next_in_aot) = case entry {
        ast.TableHeader(ast.Header(key: key, kind: kind, trivia: _)) -> #(
          key_to_strings(key),
          kind == ast.ArrayOfTablesHeader,
        )
        _ -> #(active_table, in_array_of_tables)
      }
      let conflicts =
        entry_conflicts_with_target(
          entry,
          active_table,
          in_array_of_tables,
          target,
        )
      conflicts
      || array_of_tables_key_conflicts(
        rest,
        next_active_table,
        next_in_aot,
        target,
      )
    }
  }
}

/// Remove an existing value from a document.
///
/// Returns `MissingEditKey` when the key path does not exist, and
/// `EmptyKeyPath` when the key path is empty.
pub fn remove(doc: Document, key: List(String)) -> Result(Document, EditError) {
  case validate_edit_key(key) {
    Error(error) -> Error(error)
    Ok(Nil) -> {
      let Document(root: ast.Table(entries: entries, header: header), ..) = doc
      let #(next_entries, removed) = remove_entries(entries, [], key)
      case removed {
        True ->
          Ok(with_root(doc, ast.Table(entries: next_entries, header: header)))
        False -> Error(MissingEditKey(key))
      }
    }
  }
}

/// Insert a standalone comment before an existing key.
///
/// The comment text may include a leading `#`, but must not contain TOML
/// comment control characters. Returns `MissingEditKey` when the target key
/// does not exist, `InvalidCommentText` when the comment is unsafe to emit, and
/// `EmptyKeyPath` when the key path is empty.
///
/// ```gleam
/// let assert Ok(doc) = tomlet.parse("released = 1979-05-27\n")
/// let assert Ok(doc) =
///   tomlet.insert_comment_before(doc, ["released"], "release date")
/// tomlet.to_string(doc)
/// // -> "
/// // # release date
/// // released = 1979-05-27
/// // "
/// ```
pub fn insert_comment_before(
  doc: Document,
  key: List(String),
  text: String,
) -> Result(Document, EditError) {
  case validate_edit_key(key), validate_comment_text(text) {
    Error(error), _ -> Error(error)
    _, Error(error) -> Error(error)
    Ok(Nil), Ok(Nil) -> {
      let Document(root: ast.Table(entries: entries, header: header), ..) = doc
      let #(updated_entries, inserted) =
        insert_comment_before_entries(
          entries,
          key,
          [],
          ast.Comment(normalize_comment_text(text)),
        )

      case inserted {
        True ->
          Ok(with_root(doc, ast.Table(entries: updated_entries, header: header)))
        False -> Error(MissingEditKey(key))
      }
    }
  }
}

fn insert_comment_before_entries(
  entries: List(ast.Entry),
  target: List(String),
  active_table: List(String),
  comment: ast.Entry,
) -> #(List(ast.Entry), Bool) {
  case entries {
    [] -> #([], False)
    [entry, ..rest] ->
      case entry {
        ast.TableHeader(header) -> {
          let table_key = header_key(header)
          use <- bool.guard(when: table_key == target, return: #(
            [comment, entry, ..rest],
            True,
          ))
          let #(updated_rest, inserted) =
            insert_comment_before_entries(rest, target, table_key, comment)
          #([entry, ..updated_rest], inserted)
        }
        ast.KeyValue(key: entry_key, ..) -> {
          let full_key = list.append(active_table, key_to_strings(entry_key))
          use <- bool.guard(when: full_key == target, return: #(
            [comment, entry, ..rest],
            True,
          ))
          let #(updated_rest, inserted) =
            insert_comment_before_entries(rest, target, active_table, comment)
          #([entry, ..updated_rest], inserted)
        }
        _ -> {
          let #(updated_rest, inserted) =
            insert_comment_before_entries(rest, target, active_table, comment)
          #([entry, ..updated_rest], inserted)
        }
      }
  }
}

fn normalize_comment_text(text: String) -> String {
  let trimmed = string.trim(text)
  case trimmed {
    "" -> "#"
    _ ->
      case string.starts_with(trimmed, "#") {
        True -> trimmed
        False -> "# " <> trimmed
      }
  }
}

fn emit_table(table: ast.Table) -> String {
  case table {
    ast.Table(entries: [], header: _) -> ""
    ast.Table(entries: entries, header: _) ->
      entries
      |> list.map(emit_entry)
      |> string.join(with: "")
  }
}

fn remove_entries(
  entries: List(ast.Entry),
  active_table: List(String),
  target: List(String),
) -> #(List(ast.Entry), Bool) {
  case entries {
    [] -> #([], False)
    [entry, ..rest] ->
      case entry {
        ast.TableHeader(ast.Header(key: key, ..)) -> {
          let table_key = key_to_strings(key)
          let #(next_rest, removed) = remove_entries(rest, table_key, target)
          #([entry, ..next_rest], removed)
        }
        ast.KeyValue(key: key, ..) -> {
          let full_key = list.append(active_table, key_to_strings(key))
          let #(next_rest, removed) = remove_entries(rest, active_table, target)
          case full_key == target {
            True -> #(next_rest, True)
            False -> #([entry, ..next_rest], removed)
          }
        }
        _ -> {
          let #(next_rest, removed) = remove_entries(rest, active_table, target)
          #([entry, ..next_rest], removed)
        }
      }
  }
}

fn emit_entry(entry: ast.Entry) -> String {
  case entry {
    ast.KeyValue(leading, key, value, trailing) ->
      emit_trivia(leading)
      <> emit_key(key)
      <> " = "
      <> emit_value(value)
      <> emit_trivia(trailing)
    ast.TableHeader(header) -> emit_header(header) <> "\n"
    ast.Comment(text) -> text <> "\n"
    ast.BlankLine -> "\n"
  }
}

fn emit_header(header: ast.Header) -> String {
  let ast.Header(key: key, kind: kind, trivia: trailing) = header
  case kind {
    ast.StandardTable -> "[" <> emit_key(key) <> "]"
    ast.ArrayOfTablesHeader -> "[[" <> emit_key(key) <> "]]"
  }
  <> emit_trivia(trailing)
}

fn emit_key(key: ast.Key) -> String {
  let ast.Key(segments) = key
  segments
  |> list.map(emit_key_segment)
  |> string.join(with: ".")
}

fn emit_key_segment(segment: ast.KeySegment) -> String {
  case segment {
    ast.BareKeySegment(text) -> text
    ast.QuotedKeySegment(_, source_text) -> source_text
  }
}

fn emit_value(value: ast.Value) -> String {
  case value {
    ast.Int(_, source_text) -> source_text
    ast.Float(_, source_text) -> source_text
    ast.SpecialFloat(_, source_text) -> source_text
    ast.Bool(_, source_text) -> source_text
    ast.String(_, _, source_text) -> source_text
    ast.Date(source_text) -> source_text
    ast.Time(source_text) -> source_text
    ast.DateTime(source_text) -> source_text
    ast.Array(_, source_text, _) -> source_text
    ast.InlineTable(_, source_text) -> source_text
    ast.ArrayOfTables(items) ->
      items
      |> list.map(emit_table)
      |> string.join(with: "")
  }
}

fn emit_inline_table(entries: List(ast.InlineTableEntry)) -> String {
  case entries {
    [] -> "{}"
    _ ->
      "{ "
      <> {
        entries
        |> list.map(emit_inline_table_entry)
        |> string.join(with: ", ")
      }
      <> " }"
  }
}

fn emit_inline_table_entry(entry: ast.InlineTableEntry) -> String {
  let ast.InlineTableEntry(leading, key, value, trailing) = entry
  emit_trivia(leading)
  <> emit_key(key)
  <> " = "
  <> emit_value(value)
  <> emit_trivia(trailing)
}

// Inline comments exist only in source_text, including comments in nested values.
fn emit_updated_inline_table(
  original: List(ast.InlineTableEntry),
  updated: List(ast.InlineTableEntry),
  source_text: String,
  target: List(String),
) -> String {
  use <- bool.guard(
    when: !string.contains(source_text, "#"),
    return: emit_inline_table(updated),
  )
  let tokens = william.tokenise(william.new(), source_text)
  case
    list.any(tokens, fn(token) {
      case token {
        william.Comment(_) -> True
        _ -> False
      }
    })
  {
    True -> rewrite_inline_table(tokens, original, updated, target, [])
    False -> emit_inline_table(updated)
  }
}

fn rewrite_inline_table(
  tokens: List(william.Token),
  original: List(ast.InlineTableEntry),
  updated: List(ast.InlineTableEntry),
  target: List(String),
  fragments: List(String),
) -> String {
  case tokens, original, updated {
    [william.Equal, ..rest], [before, ..original], [after, ..updated] -> {
      let #(trivia, rest) = list.split_while(rest, inline_token_is_trivia)
      let #(value_tokens, rest) = take_inline_value_tokens(rest, 0, [])
      let value_text = case
        before.value == after.value,
        key_to_strings(before.key) == target
      {
        True, _ -> william.to_source(value_tokens)
        False, True -> emit_value(after.value)
        False, False ->
          case before.value, after.value {
            ast.InlineTable(old_entries, _), ast.InlineTable(new_entries, _) ->
              rewrite_inline_table(
                value_tokens,
                old_entries,
                new_entries,
                list.drop(target, list.length(key_to_strings(before.key))),
                [],
              )
            _, _ -> emit_value(after.value)
          }
      }
      let separator = case original, updated {
        [], [_, ..] ->
          case list.drop_while(rest, inline_token_is_trivia) {
            [william.Comma, ..] -> ""
            _ -> ","
          }
        _, _ -> ""
      }
      rewrite_inline_table(rest, original, updated, target, [
        separator,
        value_text,
        william.to_source(trivia),
        "=",
        ..fragments
      ])
    }
    [william.CloseBrace], [], [entry] ->
      ["}", "\n", emit_inline_table_entry(entry), " ", ..fragments]
      |> list.reverse
      |> string.concat
    [token, ..rest], _, _ ->
      rewrite_inline_table(rest, original, updated, target, [
        william.to_source([token]),
        ..fragments
      ])
    [], _, _ -> fragments |> list.reverse |> string.concat
  }
}

fn inline_token_is_trivia(token: william.Token) -> Bool {
  case token {
    william.Whitespace(_) | william.EndOfLine(_) | william.Comment(_) -> True
    _ -> False
  }
}

fn take_inline_value_tokens(
  tokens: List(william.Token),
  depth: Int,
  collected: List(william.Token),
) -> #(List(william.Token), List(william.Token)) {
  case tokens {
    [] -> #(list.reverse(collected), [])
    [token, ..rest] -> {
      let next_depth = case token {
        william.OpenBracket | william.OpenBrace -> depth + 1
        william.CloseBracket | william.CloseBrace -> depth - 1
        _ -> depth
      }
      let collected = [token, ..collected]
      case next_depth {
        0 -> #(list.reverse(collected), rest)
        _ -> take_inline_value_tokens(rest, next_depth, collected)
      }
    }
  }
}

fn emit_trivia(trivia: ast.Trivia) -> String {
  let ast.Trivia(text) = trivia
  text
}

fn set_value(
  doc: Document,
  key: List(String),
  value: ast.Value,
) -> Result(Document, EditError) {
  use _ <- result.try(validate_edit_key(key))
  set_value_at_key(doc, edit_path(key), value)
}

// Compare decoded names but emit the original segments when inserting a key.
type EditPath {
  EditPath(names: List(String), segments: List(ast.KeySegment))
}

fn edit_path(names: List(String)) -> EditPath {
  EditPath(names, key_from_strings(names).segments)
}

fn parsed_edit_path(segments: List(ast.KeySegment)) -> EditPath {
  EditPath(key_to_strings(ast.Key(segments)), segments)
}

fn set_value_at_key(
  doc: Document,
  target: EditPath,
  value: ast.Value,
) -> Result(Document, EditError) {
  let key = target.names
  let ast.Table(entries: entries, header: header) = doc.root
  use <- bool.guard(
    when: list.any(entries, fn(entry) {
      case entry {
        ast.TableHeader(ast.Header(
          kind: ast.ArrayOfTablesHeader,
          key: table_key,
          ..,
        )) -> key_utils.starts_with(key, key_to_strings(table_key))
        _ -> False
      }
    }),
    return: Error(KeyConflict(key)),
  )
  use #(updated_entries, found) <- result.try(update_existing_entries(
    entries,
    [],
    target,
    value,
  ))
  use <- bool.guard(
    when: found,
    return: Ok(with_root(
      doc,
      ast.Table(entries: updated_entries, header: header),
    )),
  )
  use <- bool.guard(
    when: new_key_conflicts(entries, key),
    return: Error(KeyConflict(key)),
  )
  use #(parent, leaf) <- result.try(result.replace_error(
    parent_and_leaf(target.segments),
    EmptyKeyPath,
  ))
  let appended_entries =
    insert_appended_entry(updated_entries, target.segments, parent, leaf, value)
  Ok(with_root(doc, ast.Table(entries: appended_entries, header: header)))
}

fn update_key_value_entry(
  entry: ast.Entry,
  leading: ast.Trivia,
  key: ast.Key,
  entry_value: ast.Value,
  trailing: ast.Trivia,
  rest: List(ast.Entry),
  active_table: List(String),
  next_active_table: List(String),
  target: EditPath,
  value: ast.Value,
) -> Result(#(List(ast.Entry), Bool), EditError) {
  let full_key = list.append(active_table, key_to_strings(key))
  use <- bool.guard(
    when: full_key == target.names,
    return: Ok(#([ast.KeyValue(leading, key, value, trailing), ..rest], True)),
  )
  case entry_value {
    ast.InlineTable(inline_entries, source_text) -> {
      use <- bool.lazy_guard(
        when: !key_utils.starts_with(target.names, full_key),
        return: fn() {
          use #(updated_rest, found) <- result.try(update_existing_entries(
            rest,
            next_active_table,
            target,
            value,
          ))
          Ok(#([entry, ..updated_rest], found))
        },
      )
      use updated_inline_entries <- result.try(update_inline_entries(
        inline_entries,
        full_key,
        target,
        value,
      ))
      let updated_value =
        ast.InlineTable(
          updated_inline_entries,
          emit_updated_inline_table(
            inline_entries,
            updated_inline_entries,
            source_text,
            list.drop(target.names, list.length(full_key)),
          ),
        )
      Ok(#([ast.KeyValue(leading, key, updated_value, trailing), ..rest], True))
    }
    _ -> {
      use #(updated_rest, found) <- result.try(update_existing_entries(
        rest,
        next_active_table,
        target,
        value,
      ))
      Ok(#([entry, ..updated_rest], found))
    }
  }
}

fn update_existing_entries(
  entries: List(ast.Entry),
  active_table: List(String),
  target: EditPath,
  value: ast.Value,
) -> Result(#(List(ast.Entry), Bool), EditError) {
  case entries {
    [] -> Ok(#([], False))
    [entry, ..rest] -> {
      let next_active_table = case entry {
        ast.TableHeader(header) -> header_key(header)
        _ -> active_table
      }

      case entry {
        ast.KeyValue(
          leading: leading,
          key: key,
          value: entry_value,
          trailing: trailing,
        ) ->
          update_key_value_entry(
            entry,
            leading,
            key,
            entry_value,
            trailing,
            rest,
            active_table,
            next_active_table,
            target,
            value,
          )
        _ -> {
          use #(updated_rest, found) <- result.try(update_existing_entries(
            rest,
            next_active_table,
            target,
            value,
          ))
          Ok(#([entry, ..updated_rest], found))
        }
      }
    }
  }
}

fn update_inline_entries(
  entries: List(ast.InlineTableEntry),
  active_path: List(String),
  target: EditPath,
  value: ast.Value,
) -> Result(List(ast.InlineTableEntry), EditError) {
  case entries {
    [] -> {
      let relative = list.drop(target.segments, list.length(active_path))
      Ok([
        ast.InlineTableEntry(
          leading: ast.Trivia(""),
          key: ast.Key(relative),
          value: value,
          trailing: ast.Trivia(""),
        ),
      ])
    }
    [entry, ..rest] -> {
      let full_key = list.append(active_path, key_to_strings(entry.key))
      use <- bool.guard(
        when: full_key == target.names,
        return: Ok([ast.InlineTableEntry(..entry, value: value), ..rest]),
      )
      use <- bool.guard(
        when: key_utils.starts_with(full_key, target.names),
        return: Error(KeyConflict(target.names)),
      )
      use <- bool.lazy_guard(
        when: !key_utils.starts_with(target.names, full_key),
        return: fn() {
          use updated_rest <- result.try(update_inline_entries(
            rest,
            active_path,
            target,
            value,
          ))
          Ok([entry, ..updated_rest])
        },
      )
      case entry.value {
        ast.InlineTable(nested_entries, source_text) -> {
          use updated <- result.try(update_inline_entries(
            nested_entries,
            full_key,
            target,
            value,
          ))
          let updated_value =
            ast.InlineTable(
              updated,
              emit_updated_inline_table(
                nested_entries,
                updated,
                source_text,
                list.drop(target.names, list.length(full_key)),
              ),
            )
          Ok([ast.InlineTableEntry(..entry, value: updated_value), ..rest])
        }
        _ -> Error(KeyConflict(target.names))
      }
    }
  }
}

// Append a brand-new key/value, choosing between a `[parent]` header and a
// dotted key. When `parent` is a table that exists only because it was defined
// by dotted keys, synthesizing a `[parent]` header would be rejected by the
// parser (a dotted-defined table cannot be re-opened with a header), so the new
// key is emitted as a dotted key under the nearest enclosing explicit table.
fn insert_appended_entry(
  entries: List(ast.Entry),
  key: List(ast.KeySegment),
  parent: List(ast.KeySegment),
  leaf: ast.KeySegment,
  value: ast.Value,
) -> List(ast.Entry) {
  let dotted_anchor = case parent {
    [] -> Error(Nil)
    _ -> dotted_key_context(entries, [], key_to_strings(ast.Key(parent)))
  }
  case dotted_anchor {
    Ok(anchor) -> {
      let #(parent, relative) = list.split(key, list.length(anchor))
      append_new_entry(entries, parent, new_key_value(relative, value))
    }
    Error(Nil) ->
      append_new_entry(entries, parent, new_key_value([leaf], value))
  }
}

// When `parent` is realized only through dotted keys (no explicit standard-table
// header), return the table context (`active_table`) the dotted family lives in
// so the new key can be appended there as a dotted key. The context must be a
// proper ancestor of `parent`, not a child table that also contains its keys.
fn dotted_key_context(
  entries: List(ast.Entry),
  active_table: List(String),
  parent: List(String),
) -> Result(List(String), Nil) {
  case entries {
    [] -> Error(Nil)
    [entry, ..rest] -> {
      let next_active_table = case entry {
        ast.TableHeader(header) -> header_key(header)
        _ -> active_table
      }
      case entry {
        ast.KeyValue(key: key, ..) -> {
          let full_key = list.append(active_table, key_to_strings(key))
          use <- bool.guard(
            when: key_utils.starts_with(parent, active_table)
              && active_table != parent
              && key_utils.starts_with(full_key, parent)
              && full_key != parent,
            return: Ok(active_table),
          )
          dotted_key_context(rest, next_active_table, parent)
        }
        _ -> dotted_key_context(rest, next_active_table, parent)
      }
    }
  }
}

fn append_new_entry(
  entries: List(ast.Entry),
  parent: List(ast.KeySegment),
  new_entry: ast.Entry,
) -> List(ast.Entry) {
  case parent {
    [] -> append_root_entry(entries, new_entry)
    _ -> {
      let #(updated_entries, found) =
        append_table_entry(entries, key_to_strings(ast.Key(parent)), new_entry)
      case found {
        True -> updated_entries
        False -> list.append(entries, [new_table_header(parent), new_entry])
      }
    }
  }
}

fn append_root_entry(
  entries: List(ast.Entry),
  new_entry: ast.Entry,
) -> List(ast.Entry) {
  append_to_section(entries, new_entry)
}

fn append_table_entry(
  entries: List(ast.Entry),
  parent: List(String),
  new_entry: ast.Entry,
) -> #(List(ast.Entry), Bool) {
  case entries {
    [] -> #([], False)
    [entry, ..rest] ->
      case entry {
        ast.TableHeader(header) ->
          case
            header_key(header) == parent && header_is_standard_table(header)
          {
            True -> {
              let #(updated_rest, found) = append_inside_table(rest, new_entry)
              #([entry, ..updated_rest], found)
            }
            False -> {
              let #(updated_rest, found) =
                append_table_entry(rest, parent, new_entry)
              #([entry, ..updated_rest], found)
            }
          }
        _ -> {
          let #(updated_rest, found) =
            append_table_entry(rest, parent, new_entry)
          #([entry, ..updated_rest], found)
        }
      }
  }
}

fn append_inside_table(
  entries: List(ast.Entry),
  new_entry: ast.Entry,
) -> #(List(ast.Entry), Bool) {
  #(append_to_section(entries, new_entry), True)
}

// Append a key/value pair to the section that `entries` starts with. When
// another header follows, the new pair goes after the section's last key/value
// pair, so blank lines and comments above the next header stay with it.
fn append_to_section(
  entries: List(ast.Entry),
  new_entry: ast.Entry,
) -> List(ast.Entry) {
  let #(section, rest) =
    list.split_while(entries, fn(entry) {
      case entry {
        ast.TableHeader(_) -> False
        _ -> True
      }
    })
  let #(trivia, body) =
    list.split_while(list.reverse(section), fn(entry) {
      case entry {
        ast.Comment(_) | ast.BlankLine -> True
        _ -> False
      }
    })
  case rest, body {
    [], _ -> list.flatten([section, [new_entry], rest])
    _, _ ->
      list.flatten([
        list.reverse(body),
        [new_entry],
        list.reverse(trivia),
        rest,
      ])
  }
}

fn new_key_conflicts(entries: List(ast.Entry), target: List(String)) -> Bool {
  new_key_conflicts_with_table(entries, [], target)
}

fn new_key_conflicts_with_table(
  entries: List(ast.Entry),
  active_table: List(String),
  target: List(String),
) -> Bool {
  case entries {
    [] -> False
    [entry, ..rest] -> {
      let next_active_table = case entry {
        ast.TableHeader(header) -> header_key(header)
        _ -> active_table
      }

      case entry {
        ast.TableHeader(header) ->
          header_conflicts_with_new_key(header, target)
          || new_key_conflicts_with_table(rest, next_active_table, target)
        ast.KeyValue(key: key, ..) -> {
          let full_key = list.append(active_table, key_to_strings(key))
          key_path_conflicts(full_key, target)
          || new_key_conflicts_with_table(rest, next_active_table, target)
        }
        _ -> new_key_conflicts_with_table(rest, next_active_table, target)
      }
    }
  }
}

fn header_conflicts_with_new_key(
  header: ast.Header,
  target: List(String),
) -> Bool {
  let ast.Header(kind: kind, ..) = header
  let key = header_key(header)
  case kind {
    ast.StandardTable -> target == key || key_utils.starts_with(key, target)
    ast.ArrayOfTablesHeader -> key_path_conflicts(key, target)
  }
}

fn key_path_conflicts(existing: List(String), target: List(String)) -> Bool {
  key_utils.conflicts(existing, target)
}

fn new_key_value(path: List(ast.KeySegment), value: ast.Value) -> ast.Entry {
  ast.KeyValue(
    leading: ast.Trivia(""),
    key: ast.Key(path),
    value: value,
    trailing: ast.Trivia("\n"),
  )
}

fn new_table_header(key: List(ast.KeySegment)) -> ast.Entry {
  ast.TableHeader(ast.Header(
    key: ast.Key(key),
    kind: ast.StandardTable,
    trivia: ast.Trivia(""),
  ))
}

fn parent_and_leaf(key: List(a)) -> Result(#(List(a), a), Nil) {
  case key {
    [] -> Error(Nil)
    [leaf] -> Ok(#([], leaf))
    [segment, ..rest] -> {
      case parent_and_leaf(rest) {
        Ok(#(parent, leaf)) -> Ok(#([segment, ..parent], leaf))
        Error(Nil) -> Error(Nil)
      }
    }
  }
}

fn header_key(header: ast.Header) -> List(String) {
  let ast.Header(key: key, kind: _, trivia: _) = header
  key_to_strings(key)
}

fn header_is_standard_table(header: ast.Header) -> Bool {
  let ast.Header(kind: kind, ..) = header
  kind == ast.StandardTable
}

fn key_to_strings(key: ast.Key) -> List(String) {
  key_utils.to_strings(key)
}

fn key_from_strings(segments: List(String)) -> ast.Key {
  ast.Key(list.map(segments, key_segment_from_string))
}

fn key_segment_from_string(segment: String) -> ast.KeySegment {
  case key_utils.is_bare_key(segment) {
    True -> ast.BareKeySegment(segment)
    False -> ast.QuotedKeySegment(segment, basic_string_repr(segment))
  }
}

fn validate_edit_key(key: List(String)) -> Result(Nil, EditError) {
  case key {
    [] -> Error(EmptyKeyPath)
    _ -> validate_key_segments(key)
  }
}

fn validate_key_segments(key: List(String)) -> Result(Nil, EditError) {
  case key {
    [] -> Ok(Nil)
    [segment, ..rest] ->
      case string.contains(segment, "\n") || string.contains(segment, "\r") {
        True -> Error(InvalidKeySegment(segment))
        False -> validate_key_segments(rest)
      }
  }
}

fn validate_comment_text(text: String) -> Result(Nil, EditError) {
  text
  |> string.to_utf_codepoints
  |> validate_comment_codepoints
}

fn validate_comment_codepoints(
  codepoints: List(UtfCodepoint),
) -> Result(Nil, EditError) {
  case codepoints {
    [] -> Ok(Nil)
    [codepoint, ..rest] -> {
      let value = string.utf_codepoint_to_int(codepoint)
      case { value <= 8 } || { value >= 10 && value <= 31 } || value == 127 {
        True -> Error(InvalidCommentText)
        False -> validate_comment_codepoints(rest)
      }
    }
  }
}

fn basic_string_repr(value: String) -> String {
  "\"" <> escape_basic_string(value) <> "\""
}

fn escape_basic_string(value: String) -> String {
  value
  |> string.to_utf_codepoints
  |> escape_basic_string_codepoints
}

fn escape_basic_string_codepoints(codepoints: List(UtfCodepoint)) -> String {
  case codepoints {
    [] -> ""
    [codepoint, ..rest] -> {
      let codepoint_int = string.utf_codepoint_to_int(codepoint)
      let escaped = case codepoint_int {
        8 -> "\\b"
        9 -> "\\t"
        10 -> "\\n"
        12 -> "\\f"
        13 -> "\\r"
        34 -> "\\\""
        92 -> "\\\\"
        i if i < 32 || i == 127 -> "\\u" <> padded_hex(i)
        _ -> string.from_utf_codepoints([codepoint])
      }
      escaped <> escape_basic_string_codepoints(rest)
    }
  }
}

fn padded_hex(value: Int) -> String {
  // Total: `to_base_string` only fails on an invalid base, and 16 is valid.
  // The assert cannot fail; a fallback string would be a silent error instead.
  // nolint: assert_ok_pattern
  let assert Ok(hex) = int.to_base_string(value, 16)
  case string.length(hex) {
    1 -> "000" <> hex
    2 -> "00" <> hex
    3 -> "0" <> hex
    _ -> hex
  }
}

// ---- Merging ----

/// How merges combine an array that exists in both documents.
///
/// Variants are part of the stable public API. Adding, removing, or renaming a
/// variant is treated as a breaking change.
pub type ArrayStrategy {
  /// The overlay's array replaces the base array. This is the default.
  ReplaceArrays

  /// The overlay's items are appended after the base items. Applies to inline
  /// arrays and to `[[arrays of tables]]`. When one side is an inline array and
  /// the other an array of tables, the overlay replaces the base instead.
  AppendArrays
}

/// What merges do when a table in one document meets a non-table value at the
/// same key path in the other. Arrays of tables count as arrays, not tables.
///
/// Variants are part of the stable public API. Adding, removing, or renaming a
/// variant is treated as a breaking change.
pub type ConflictStrategy {
  /// The overlay's value replaces the base value. This is the default.
  OverlayWins

  /// The merge fails with `MergeTypeConflict`.
  RejectConflict
}

/// Errors returned by merges.
///
/// Variants are part of the stable public API. Adding, removing, or renaming a
/// variant is treated as a breaking change.
pub type MergeError {
  /// A table and a non-table value meet at this key path, and the merge was
  /// configured with `RejectConflict`.
  MergeTypeConflict(key: List(String))

  /// The overlay value at this key path cannot be written into the base
  /// document, for example an array of tables nested inside a base inline
  /// table.
  MergeEditFailed(key: List(String), error: EditError)
}

/// Options for `merge_with`, `merge_all_with`, and `merge_values_with`.
///
/// Build options with `merge_options` and the `merge_*` setters.
pub opaque type MergeOptions {
  MergeOptions(arrays: ArrayStrategy, conflicts: ConflictStrategy)
}

/// Default merge options: `ReplaceArrays` and `OverlayWins`.
pub fn merge_options() -> MergeOptions {
  MergeOptions(arrays: ReplaceArrays, conflicts: OverlayWins)
}

/// Set how arrays present in both documents are combined.
pub fn merge_arrays(
  options: MergeOptions,
  strategy: ArrayStrategy,
) -> MergeOptions {
  MergeOptions(..options, arrays: strategy)
}

/// Set what happens when a table meets a non-table value.
pub fn merge_type_conflicts(
  options: MergeOptions,
  strategy: ConflictStrategy,
) -> MergeOptions {
  MergeOptions(..options, conflicts: strategy)
}

/// Overlay one document onto another using the default options.
///
/// Values in `over` win and tables merge recursively, so an overlay only needs
/// the keys it changes. When the result is written:
///
/// - Surviving base keys keep their order and comments, including comments on
///   table headers. Line endings follow the base. Spacing around `=` can change.
/// - Overridden values are replaced in place using the overlay's lexical form.
/// - New key/value assignments keep the comment lines directly above them
///   and any same-line comment. When merging individual fields from an overlay
///   inline table, comments between those fields are not copied.
/// - Tables only in the overlay are appended, in overlay order.
/// - An overlay `[table]` whose base counterpart is an inline table is merged
///   into the inline table. Comments on new keys go above the enclosing
///   assignment so the result remains valid TOML 1.0.
///
/// Merging an empty overlay returns the base document unchanged.
///
/// ```gleam
/// let assert Ok(base) =
///   tomlet.parse("[sun]\ntemp = \"hot\"\nradius = \"really big\"\n")
/// let assert Ok(over) = tomlet.parse("[sun]\ntemp = \"cool\"\n")
/// let assert Ok(doc) = tomlet.merge(base, over)
/// tomlet.to_string(doc)
/// // -> "
/// // [sun]
/// // temp = \"cool\"
/// // radius = \"really big\"
/// // "
/// ```
pub fn merge(base: Document, over: Document) -> Result(Document, MergeError) {
  merge_with(base, over, merge_options())
}

/// Overlay one document onto another using the given options.
pub fn merge_with(
  base: Document,
  over: Document,
  options: MergeOptions,
) -> Result(Document, MergeError) {
  let ast.Table(entries: entries, header: _) = over.root
  merge_entries(
    base,
    entries,
    MergeState(options: options, active: [], comments: [], replaced: []),
  )
}

/// Merge documents in order using the default options. Later documents win.
///
/// `merge_all([])` returns `new()`, and a single document is returned as is.
pub fn merge_all(docs: List(Document)) -> Result(Document, MergeError) {
  merge_all_with(docs, merge_options())
}

/// Merge documents in order using the given options. Later documents win.
pub fn merge_all_with(
  docs: List(Document),
  options: MergeOptions,
) -> Result(Document, MergeError) {
  case docs {
    [] -> Ok(new())
    [first, ..rest] ->
      list.try_fold(rest, first, fn(acc, doc) { merge_with(acc, doc, options) })
  }
}

/// Merge two values using the default options, without any formatting.
///
/// Tables (`InlineTableValue` or `StandardTableValue`) merge recursively and
/// keep the base table's kind. Dotted entry keys are normalized into nested
/// tables. Inside an inline result, standard tables become inline tables and
/// arrays of tables become arrays of inline tables so the result can be written
/// with `set_inline_table`. For any other pair of values the overlay wins.
pub fn merge_values(base: Value, over: Value) -> Value {
  // `OverlayWins` never reports a conflict, so the fallback is unreachable.
  merge_values_at(base, over, [], merge_options())
  |> result.unwrap(over)
}

/// Merge two values using the given options, without any formatting.
pub fn merge_values_with(
  base: Value,
  over: Value,
  options: MergeOptions,
) -> Result(Value, MergeError) {
  merge_values_at(base, over, [], options)
}

fn merge_values_at(
  base: Value,
  over: Value,
  key: List(String),
  options: MergeOptions,
) -> Result(Value, MergeError) {
  case table_value_entries(base), table_value_entries(over) {
    Ok(base_entries), Ok(over_entries) -> {
      let table = case base {
        InlineTableValue(_) -> InlineTableValue
        _ -> StandardTableValue
      }
      use merged <- result.try(
        list.try_fold(
          group_table_entries(over_entries, table),
          group_table_entries(base_entries, table),
          fn(acc, entry) { merge_value_entry(acc, entry, key, options) },
        ),
      )
      let entries = list.map(merged, fn(entry) { #([entry.0], entry.1) })
      case base {
        InlineTableValue(_) ->
          Ok(InlineTableValue(inline_merge_entries(entries)))
        _ -> Ok(table(entries))
      }
    }
    Ok(_), Error(Nil) | Error(Nil), Ok(_) ->
      case options.conflicts {
        RejectConflict -> Error(MergeTypeConflict(key))
        OverlayWins -> Ok(over)
      }
    Error(Nil), Error(Nil) ->
      case options.arrays, base, over {
        AppendArrays, ArrayValue(a), ArrayValue(b) ->
          Ok(ArrayValue(list.append(a, b)))
        AppendArrays, ArrayOfTablesValue(a), ArrayOfTablesValue(b) ->
          Ok(ArrayOfTablesValue(list.append(a, b)))
        _, _, _ -> Ok(over)
      }
  }
}

// A standard table can be an overlay-only child or replace a scalar. Neither
// case passes through the recursive table/table merge.
fn inline_merge_entries(
  entries: List(#(List(String), Value)),
) -> List(#(List(String), Value)) {
  list.map(entries, fn(entry) { #(entry.0, inline_merge_value(entry.1)) })
}

fn inline_merge_value(value: Value) -> Value {
  case value {
    StandardTableValue(entries) | InlineTableValue(entries) ->
      InlineTableValue(inline_merge_entries(entries))
    ArrayOfTablesValue(records) ->
      ArrayValue(
        list.map(records, fn(entries) {
          InlineTableValue(inline_merge_entries(entries))
        }),
      )
    ArrayValue(items) -> ArrayValue(list.map(items, inline_merge_value))
    _ -> value
  }
}

fn merge_value_entry(
  acc: List(#(String, Value)),
  entry: #(String, Value),
  key: List(String),
  options: MergeOptions,
) -> Result(List(#(String, Value)), MergeError) {
  let #(name, over_value) = entry
  case list.key_find(acc, name) {
    Ok(base_value) -> {
      use value <- result.try(merge_values_at(
        base_value,
        over_value,
        list.append(key, [name]),
        options,
      ))
      Ok(list.key_set(acc, name, value))
    }
    Error(Nil) -> Ok(list.append(acc, [#(name, over_value)]))
  }
}

fn table_value_entries(
  value: Value,
) -> Result(List(#(List(String), Value)), Nil) {
  case value {
    InlineTableValue(entries) | StandardTableValue(entries) -> Ok(entries)
    _ -> Error(Nil)
  }
}

// Group dotted entries by their first key segment, preserving first-seen order.
fn group_table_entries(
  entries: List(#(List(String), Value)),
  table: fn(List(#(List(String), Value))) -> Value,
) -> List(#(String, Value)) {
  entries
  |> list.filter_map(fn(entry) { list.first(entry.0) })
  |> list.unique
  |> list.map(fn(name) {
    let matching =
      list.filter_map(entries, fn(entry) {
        case entry {
          #([first, ..rest], value) if first == name -> Ok(#(rest, value))
          _ -> Error(Nil)
        }
      })
    case matching {
      [#([], value)] -> #(name, value)
      _ -> {
        let children =
          group_table_entries(matching, table)
          |> list.map(fn(entry) { #([entry.0], entry.1) })
        #(name, table(children))
      }
    }
  })
}

type MergeState {
  MergeState(
    options: MergeOptions,
    // Table opened by the most recent overlay header.
    active: List(ast.KeySegment),
    // Comment lines directly above the next overlay entry, newest first.
    comments: List(String),
    // Array-of-tables runs already merged from this overlay.
    replaced: List(List(String)),
  )
}

type MergeKind {
  MissingKind
  TableKind(inline: Bool)
  ArrayKind
  ArrayOfTablesKind
  ScalarKind
}

fn merge_kind(doc: Document, key: List(String)) -> MergeKind {
  merge_kind_entries(doc.root.entries, [], key)
}

// Merge paths name literal keys, never array indexes. A descendant key or
// header is enough to identify an implicit table without collecting its fields.
fn merge_kind_entries(
  entries: List(ast.Entry),
  active: List(String),
  target: List(String),
) -> MergeKind {
  case entries {
    [] -> MissingKind
    [ast.TableHeader(header), ..rest] -> {
      let key = header_key(header)
      case key_utils.starts_with(key, target), header.kind {
        True, ast.ArrayOfTablesHeader if key == target -> ArrayOfTablesKind
        True, _ -> TableKind(inline: False)
        False, _ -> merge_kind_entries(rest, key, target)
      }
    }
    [ast.KeyValue(key: key, value: value, ..), ..rest] ->
      case
        merge_field_kind(
          list.append(active, key_to_strings(key)),
          value,
          target,
        )
      {
        MissingKind -> merge_kind_entries(rest, active, target)
        kind -> kind
      }
    [_, ..rest] -> merge_kind_entries(rest, active, target)
  }
}

fn merge_field_kind(
  key: List(String),
  value: ast.Value,
  target: List(String),
) -> MergeKind {
  case key == target, key_utils.starts_with(key, target), value {
    True, _, ast.InlineTable(..) -> TableKind(inline: True)
    True, _, ast.Array(..) -> ArrayKind
    True, _, ast.ArrayOfTables(_) -> ArrayOfTablesKind
    True, _, _ -> ScalarKind
    False, True, _ -> TableKind(inline: False)
    False, False, ast.InlineTable(entries, _) -> {
      use <- bool.guard(
        when: !key_utils.starts_with(target, key),
        return: MissingKind,
      )
      let relative = list.drop(target, list.length(key))
      entries
      |> list.find_map(fn(entry) {
        case
          merge_field_kind(key_to_strings(entry.key), entry.value, relative)
        {
          MissingKind -> Error(Nil)
          kind -> Ok(kind)
        }
      })
      |> result.unwrap(MissingKind)
    }
    False, False, _ -> MissingKind
  }
}

fn merge_entries(
  doc: Document,
  entries: List(ast.Entry),
  state: MergeState,
) -> Result(Document, MergeError) {
  case entries {
    [] -> Ok(doc)
    [ast.Comment(text), ..rest] ->
      merge_entries(
        doc,
        rest,
        MergeState(..state, comments: [text, ..state.comments]),
      )
    [ast.BlankLine, ..rest] ->
      merge_entries(doc, rest, MergeState(..state, comments: []))
    [ast.KeyValue(key: key, value: value, trailing: trailing, ..), ..rest] -> {
      let path = list.append(state.active, key.segments)
      let comments = list.reverse(state.comments)
      use doc <- result.try(merge_key_value(
        doc,
        path,
        value,
        #(comments, trailing),
        state.options,
      ))
      merge_entries(doc, rest, MergeState(..state, comments: []))
    }
    [ast.TableHeader(header), ..rest] -> {
      let path = header_key(header)
      let comments = list.reverse(state.comments)
      let in_overlay_array =
        list.any(state.replaced, fn(array_path) {
          array_path != path && key_utils.starts_with(path, array_path)
        })
      case in_overlay_array, header_is_standard_table(header) {
        True, _ -> {
          // A descendant can resume the last overlay record after other tables.
          let #(segment, rest) = take_table_segment(rest, path, [])
          let doc =
            append_entries(
              doc,
              list.flatten([
                list.map(comments, ast.Comment),
                [ast.TableHeader(header)],
                segment,
              ]),
            )
          merge_entries(
            doc,
            rest,
            MergeState(..state, active: header.key.segments, comments: []),
          )
        }
        False, True -> {
          use doc <- result.try(merge_table_header(
            doc,
            header,
            comments,
            state.options,
          ))
          merge_entries(
            doc,
            rest,
            MergeState(..state, active: header.key.segments, comments: []),
          )
        }
        False, False -> {
          let #(segment, rest) = take_table_segment(rest, path, [])
          use doc <- result.try(merge_array_table(
            doc,
            path,
            list.flatten([
              list.map(comments, ast.Comment),
              [ast.TableHeader(header)],
              segment,
            ]),
            state,
          ))
          merge_entries(
            doc,
            rest,
            MergeState(
              ..state,
              active: header.key.segments,
              comments: [],
              replaced: [path, ..state.replaced],
            ),
          )
        }
      }
    }
  }
}

// Collect a section and its descendants, leaving trailing comments and blank
// lines with the next entry they precede.
fn take_table_segment(
  entries: List(ast.Entry),
  path: List(String),
  collected: List(ast.Entry),
) -> #(List(ast.Entry), List(ast.Entry)) {
  case entries {
    [ast.TableHeader(header) as entry, ..rest] ->
      case key_utils.starts_with(header_key(header), path) {
        True -> take_table_segment(rest, path, [entry, ..collected])
        False -> finish_table_segment(collected, entries)
      }
    [entry, ..rest] -> take_table_segment(rest, path, [entry, ..collected])
    [] -> finish_table_segment(collected, [])
  }
}

fn finish_table_segment(
  collected: List(ast.Entry),
  rest: List(ast.Entry),
) -> #(List(ast.Entry), List(ast.Entry)) {
  let #(trailing, body) =
    list.split_while(collected, fn(entry) {
      case entry {
        ast.Comment(_) | ast.BlankLine -> True
        _ -> False
      }
    })
  #(list.reverse(body), list.append(list.reverse(trailing), rest))
}

fn merge_key_value(
  doc: Document,
  segments: List(ast.KeySegment),
  value: ast.Value,
  decoration: #(List(String), ast.Trivia),
  options: MergeOptions,
) -> Result(Document, MergeError) {
  let key = parsed_edit_path(segments)
  let path = key.names
  use doc <- result.try(clear_blocking_prefixes(doc, path, False, options, 1))
  let kind = merge_kind(doc, path)
  case value, kind {
    _, MissingKind -> {
      use doc <- result.try(merge_set(doc, key, value))
      Ok(decorate_new_entry(doc, path, decoration))
    }
    ast.InlineTable(entries, source_text: _), TableKind(_) ->
      list.try_fold(entries, doc, fn(doc, entry) {
        merge_key_value(
          doc,
          list.append(segments, entry.key.segments),
          entry.value,
          #([], ast.Trivia("")),
          options,
        )
      })
    ast.InlineTable(..), _ | _, TableKind(_) -> {
      use <- bool.guard(
        when: options.conflicts == RejectConflict,
        return: Error(MergeTypeConflict(path)),
      )
      merge_replace(doc, key, value, kind)
    }
    ast.Array(items, ..), ArrayKind if options.arrays == AppendArrays ->
      merge_append_array(doc, key, items)
    _, _ -> merge_replace(doc, key, value, kind)
  }
}

fn merge_set(
  doc: Document,
  path: EditPath,
  value: ast.Value,
) -> Result(Document, MergeError) {
  set_value_at_key(doc, path, value)
  |> result.map_error(MergeEditFailed(path.names, _))
}

// Replace whatever the base holds at `path`. Values written as key/value pairs
// are replaced in place; header-defined or dotted tables and arrays of tables
// are removed first so the new value can be inserted.
fn merge_replace(
  doc: Document,
  path: EditPath,
  value: ast.Value,
  kind: MergeKind,
) -> Result(Document, MergeError) {
  let doc = case kind {
    ArrayOfTablesKind | TableKind(inline: False) ->
      remove_subtree(doc, path.names)
    _ -> doc
  }
  merge_set(doc, path, value)
}

fn merge_append_array(
  doc: Document,
  path: EditPath,
  items: List(ast.ArrayItem),
) -> Result(Document, MergeError) {
  case path.get(doc.root, path.names) {
    Ok(ast.Array(base_items, source, closing)) -> {
      let multiline = string.contains(source, "\n")
      let indentation = array_indentation(base_items)
      let items =
        list.map(items, appended_array_item(_, multiline, indentation))
      let items = list.append(base_items, items)
      let source = emit_preserved_array(items, closing, multiline)
      merge_set(doc, path, ast.Array(items, source, closing))
    }
    _ ->
      merge_set(
        doc,
        path,
        ast.Array(items, emit_array_items(items), ast.Trivia("")),
      )
  }
}

fn appended_array_item(
  item: ast.ArrayItem,
  multiline: Bool,
  indentation: String,
) -> ast.ArrayItem {
  let ast.ArrayItem(
    leading: ast.Trivia(leading),
    value: value,
    trailing: ast.Trivia(trailing),
  ) = item
  use <- bool.guard(
    when: !multiline,
    return: ast.ArrayItem(ast.Trivia(""), value, ast.Trivia("")),
  )
  let leading = case string.contains(leading, "\n") {
    True -> leading
    False -> "\n" <> indentation
  }
  let trailing = case string.contains(trailing, "#") {
    True -> trailing
    False -> ""
  }
  ast.ArrayItem(ast.Trivia(leading), value, ast.Trivia(trailing))
}

// Walk the proper prefixes of `path` and clear any base value that would stop
// a table from existing there.
fn clear_blocking_prefixes(
  doc: Document,
  path: List(String),
  for_header: Bool,
  options: MergeOptions,
  length: Int,
) -> Result(Document, MergeError) {
  use <- bool.guard(when: length >= list.length(path), return: Ok(doc))
  let prefix = list.take(path, length)
  case merge_kind(doc, prefix) {
    MissingKind -> Ok(doc)
    TableKind(_) ->
      clear_blocking_prefixes(doc, path, for_header, options, length + 1)
    kind -> {
      use <- bool.guard(
        when: options.conflicts == RejectConflict,
        return: Error(MergeTypeConflict(prefix)),
      )
      clear_for_table(doc, prefix, for_header, kind)
    }
  }
}

// Make room for a table at `path`. Overlay headers need the base value gone so
// a header can be appended; overlay key/value pairs turn it into `{}` in place.
fn clear_for_table(
  doc: Document,
  path: List(String),
  for_header: Bool,
  kind: MergeKind,
) -> Result(Document, MergeError) {
  let empty = ast.InlineTable([], "{}")
  case kind {
    ArrayOfTablesKind -> Ok(remove_subtree(doc, path))
    _ if for_header -> {
      let ast.Table(entries: entries, header: header) = doc.root
      case remove_entries(entries, [], path) {
        #(entries, True) -> Ok(with_root(doc, ast.Table(entries, header)))
        #(_, False) -> merge_set(doc, edit_path(path), empty)
      }
    }
    _ -> merge_set(doc, edit_path(path), empty)
  }
}

fn merge_table_header(
  doc: Document,
  header: ast.Header,
  comments: List(String),
  options: MergeOptions,
) -> Result(Document, MergeError) {
  let path = header_key(header)
  use doc <- result.try(clear_blocking_prefixes(doc, path, True, options, 1))
  case merge_kind(doc, path) {
    TableKind(_) -> Ok(doc)
    MissingKind -> insert_merge_header(doc, header, path, comments)
    _ if options.conflicts == RejectConflict -> Error(MergeTypeConflict(path))
    kind -> {
      use doc <- result.try(clear_for_table(doc, path, True, kind))
      insert_merge_header(doc, header, path, comments)
    }
  }
}

fn insert_merge_header(
  doc: Document,
  header: ast.Header,
  path: List(String),
  comments: List(String),
) -> Result(Document, MergeError) {
  use <- bool.lazy_guard(when: !inside_inline_table(doc, path), return: fn() {
    Ok(append_entries(
      doc,
      list.append(list.map(comments, ast.Comment), [
        ast.TableHeader(header),
      ]),
    ))
  })
  use doc <- result.try(merge_set(
    doc,
    parsed_edit_path(header.key.segments),
    ast.InlineTable([], "{}"),
  ))
  Ok(decorate_new_entry(doc, path, #(comments, header.trivia)))
}

fn merge_array_table(
  doc: Document,
  path: List(String),
  segment: List(ast.Entry),
  state: MergeState,
) -> Result(Document, MergeError) {
  let options = state.options
  use doc <- result.try(clear_blocking_prefixes(doc, path, True, options, 1))
  let first_run = !list.contains(state.replaced, path)
  use doc <- result.try(case merge_kind(doc, path) {
    MissingKind -> Ok(doc)
    ArrayOfTablesKind ->
      case first_run && options.arrays == ReplaceArrays {
        True -> Ok(remove_subtree(doc, path))
        False -> Ok(doc)
      }
    ArrayKind -> Ok(remove_subtree(doc, path))
    TableKind(_) if options.conflicts == RejectConflict ->
      Error(MergeTypeConflict(path))
    TableKind(_) | ScalarKind -> Ok(remove_subtree(doc, path))
  })
  use <- bool.guard(
    when: inside_inline_table(doc, path),
    return: Error(MergeEditFailed(path, KeyConflict(path))),
  )
  Ok(append_entries(doc, segment))
}

fn inside_inline_table(doc: Document, path: List(String)) -> Bool {
  inside_inline_table_loop(doc, path, 1)
}

fn inside_inline_table_loop(
  doc: Document,
  path: List(String),
  length: Int,
) -> Bool {
  use <- bool.guard(when: length >= list.length(path), return: False)
  case merge_kind(doc, list.take(path, length)) {
    TableKind(inline: True) -> True
    _ -> inside_inline_table_loop(doc, path, length + 1)
  }
}

fn append_entries(doc: Document, new_entries: List(ast.Entry)) -> Document {
  let ast.Table(entries: entries, header: header) = doc.root
  let separator = case list.last(entries) {
    Ok(ast.BlankLine) | Error(Nil) -> []
    Ok(_) -> [ast.BlankLine]
  }
  with_root(
    doc,
    ast.Table(list.flatten([entries, separator, new_entries]), header),
  )
}

// Remove every header section and key/value pair at or below `path`.
fn remove_subtree(doc: Document, path: List(String)) -> Document {
  let ast.Table(entries: entries, header: header) = doc.root
  with_root(doc, ast.Table(remove_subtree_entries(entries, [], path), header))
}

fn remove_subtree_entries(
  entries: List(ast.Entry),
  active_table: List(String),
  target: List(String),
) -> List(ast.Entry) {
  case entries {
    [] -> []
    [ast.TableHeader(header) as entry, ..rest] -> {
      let table_key = header_key(header)
      case key_utils.starts_with(table_key, target) {
        True -> {
          let #(_, rest) = take_table_segment(rest, target, [])
          remove_subtree_entries(rest, table_key, target)
        }
        False -> [entry, ..remove_subtree_entries(rest, table_key, target)]
      }
    }
    [ast.KeyValue(key: key, value: value, ..) as entry, ..rest] -> {
      let full_key = list.append(active_table, key_to_strings(key))
      let rest = remove_subtree_entries(rest, active_table, target)
      case key_utils.starts_with(full_key, target) {
        True -> rest
        False -> [
          ast.KeyValue(
            ..entry,
            value: prune_inline_value(value, full_key, target),
          ),
          ..rest
        ]
      }
    }
    [entry, ..rest] -> [
      entry,
      ..remove_subtree_entries(rest, active_table, target)
    ]
  }
}

fn prune_inline_value(
  value: ast.Value,
  active: List(String),
  target: List(String),
) -> ast.Value {
  use <- bool.guard(when: !key_utils.starts_with(target, active), return: value)
  case value {
    ast.InlineTable(entries, source) -> {
      let updated =
        list.filter_map(entries, fn(entry) {
          let full_key = list.append(active, key_to_strings(entry.key))
          use <- bool.guard(
            when: key_utils.starts_with(full_key, target),
            return: Error(Nil),
          )
          Ok(
            ast.InlineTableEntry(
              ..entry,
              value: prune_inline_value(entry.value, full_key, target),
            ),
          )
        })
      use <- bool.guard(when: updated == entries, return: value)
      let tokens = william.tokenise(william.new(), source) |> list.drop(1)
      ast.InlineTable(
        updated,
        rewrite_pruned_inline_table(tokens, entries, updated, [], ""),
      )
    }
    _ -> value
  }
}

// Keep trivia even when its entry is removed; a same-line comment after a
// comma can belong to the preceding surviving entry.
fn rewrite_pruned_inline_table(
  tokens: List(william.Token),
  original: List(ast.InlineTableEntry),
  updated: List(ast.InlineTableEntry),
  fragments: List(String),
  pending_trivia: String,
) -> String {
  case original {
    [] ->
      "{"
      <> string.join(list.reverse(fragments), ",")
      <> pending_trivia
      <> william.to_source(tokens)
    [before, ..original] -> {
      let #(key_tokens, rest) =
        list.split_while(tokens, fn(token) { token != william.Equal })
      let #(value_trivia, rest) =
        list.split_while(list.drop(rest, 1), inline_token_is_trivia)
      let #(_, rest) = take_inline_value_tokens(rest, 0, [])
      let #(trailing, rest) = list.split_while(rest, inline_token_is_trivia)
      let #(trailing, rest) = case rest {
        [william.Comma, ..rest] -> #(trailing, rest)
        _ -> #([], list.append(trailing, rest))
      }
      case list.find(updated, fn(entry) { entry.key == before.key }) {
        Ok(after) -> {
          let text =
            pending_trivia
            <> william.to_source(key_tokens)
            <> "="
            <> william.to_source(value_trivia)
            <> emit_value(after.value)
            <> william.to_source(trailing)
          rewrite_pruned_inline_table(
            rest,
            original,
            updated,
            [text, ..fragments],
            "",
          )
        }
        Error(Nil) -> {
          let #(leading, _) =
            list.split_while(key_tokens, inline_token_is_trivia)
          rewrite_pruned_inline_table(
            rest,
            original,
            updated,
            fragments,
            pending_trivia
              <> william.to_source(leading)
              <> william.to_source(trailing),
          )
        }
      }
    }
  }
}

// Attach the overlay's comments to a key/value pair the merge just inserted.
// Put comments for inline children above their enclosing assignment, which
// also works in TOML 1.0.
fn decorate_new_entry(
  doc: Document,
  path: List(String),
  decoration: #(List(String), ast.Trivia),
) -> Document {
  let #(comments, ast.Trivia(trailing)) = decoration
  let trailing = case string.contains(trailing, "#") {
    True -> Some(trailing)
    False -> None
  }
  use <- bool.guard(when: comments == [] && trailing == None, return: doc)
  let entries =
    decorate_entries(
      doc.root.entries,
      [],
      path,
      list.map(comments, ast.Comment),
      trailing,
    )
  with_root(doc, ast.Table(..doc.root, entries: entries))
}

fn decorate_entries(
  entries: List(ast.Entry),
  active_table: List(String),
  target: List(String),
  comments: List(ast.Entry),
  trailing: Option(String),
) -> List(ast.Entry) {
  case entries {
    [] -> []
    [ast.KeyValue(key: key, value: value, ..) as entry, ..rest] -> {
      let full_key = list.append(active_table, key_to_strings(key))
      case
        full_key == target,
        key_utils.starts_with(target, full_key),
        value,
        trailing
      {
        True, _, _, Some(text) ->
          list.append(comments, [
            ast.KeyValue(..entry, trailing: ast.Trivia(text)),
            ..rest
          ])
        False, True, ast.InlineTable(..), Some(text) ->
          list.append(comments, [ast.Comment(string.trim(text)), entry, ..rest])
        True, _, _, None | False, True, ast.InlineTable(..), None ->
          list.append(comments, [entry, ..rest])
        _, _, _, _ -> [
          entry,
          ..decorate_entries(rest, active_table, target, comments, trailing)
        ]
      }
    }
    [entry, ..rest] -> {
      let active_table = case entry {
        ast.TableHeader(header) -> header_key(header)
        _ -> active_table
      }
      [
        entry,
        ..decorate_entries(rest, active_table, target, comments, trailing)
      ]
    }
  }
}
