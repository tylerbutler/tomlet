# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## v1.6.1 - 2026-12-12

### Fixed

- Replace deprecated `string.byte_size` calls to remove Tomlet build warnings while preserving UTF-8 byte offsets on Erlang and JavaScript.

## v1.6.0 - 2026-12-03

### Added

- Add document and value merging for layered configuration.

  Use `merge` or `merge_all` to combine configuration documents, or `merge_values` to combine plain values. Overlay values win and tables merge recursively. Document merges keep base key order, line endings, and comments on surviving entries.

  Use `merge_with`, `merge_all_with`, or `merge_values_with` with `MergeOptions` to append arrays of the same form instead of replacing them, or reject table/non-table conflicts.

### Fixed

- Keep comments above the next table attached to its header.

  The `set_*` helpers insert new keys after the table's last key, before the blank lines and comments that precede the next table header. Edits also keep same-line comments on surviving table and array-of-tables headers.
- Preserve nested arrays of tables and empty child tables when reading their parent with `get`. Indexed reads now include the subtables that belong to each record.

## v1.5.0 - 2026-11-07

### Added

- Support inserting missing keys inside existing inline tables with set_* helpers, including nested and dotted paths. Preserve internal comments during edits and reject ambiguous paths through arrays of tables with KeyConflict.

### Fixed

- Decode basic-string escapes and multiline string values in accessors and decoders while preserving source text for round trips.
- Fix inserting keys into implicit parent tables when only child tables or arrays of tables exist.
- Preserve comments and lexical forms for unchanged array items during set_array edits; keep exact source for no-op updates. Handle Unicode trivia and multiline string boundaries on both targets, and prevent JavaScript stack overflow when editing large arrays.

## v1.4.1 - 2026-08-08


#### Dependencies

##### Pin gleam to 1.18.1 and update locked dependency versions.


## v1.4.0 - 2026-07-19


#### Added

##### Add decoder-friendly dynamic parsing helpers and date/time decoders.


## v1.3.0 - 2026-06-19


#### Added

##### Tomlet now parses TOML 1.1 by default. This accepts multiline inline tables,

trailing commas in inline tables, `\xHH` and `\e` string escapes, and times
or date-times without seconds. Pass `Toml10` to `tomlet.parse_with` or
`tomlet.parse_bytes_with` to keep strict TOML 1.0 parsing.


## v1.2.0 - 2026-06-18


#### Added

##### `parse_value` for parsing standalone TOML value literals

`parse_value(input)` parses a single TOML value literal—a string, integer, float, boolean, date, time, datetime, array, or inline table—and returns it as one of Tomlet's stable public `Value` variants, without wrapping it in a key or document. For example, `parse_value("[8000, 8001]")` yields `Ok(ArrayValue([IntValue(8000), IntValue(8001)]))`. Trailing non-comment syntax is rejected rather than silently ignored, and invalid input returns a `ParseError` whose byte offset is relative to the value text itself.


## v1.1.2 - 2026-06-07


#### Fixed

##### Validate the SBOM-attestation release pipeline

A no-op changelog entry to force a patch release so the publish and SBOM-attestation workflows can be exercised end to end with the OTP 28 fix in place. No code or behavior changes.


## v1.1.1 - 2026-06-07


#### Fixed

##### Exercise the release pipeline end to end

A no-op changelog entry to force a patch release so the auto-tag, publish, and SBOM-attestation workflows can be validated after the release-machinery fixes. No code or behavior changes.


## v1.1.0 - 2026-06-07


#### Added

##### Value-level read accessors for decoding nested data

`as_string`, `as_int`, `as_bool`, `as_float`, `as_date`, `as_time`, and `as_datetime` read scalars from a `Value` already obtained via `get`, and `value_get` descends into table- and array-shaped values by key or non-negative numeric index — so nested data can be decoded without hand-walking the entry assoc lists or returning to the document root.

##### Indexed descent into arrays and arrays of tables in `get`

`get` now follows a non-negative decimal index past an array or array-of-tables segment, so paths like `get(doc, ["packages", "0", "name"])` resolve without first fetching the container and walking it by hand. Typed indexed reads compose with the value-level converters, e.g. `get(doc, path) |> result.try(as_string)`.

##### `table_keys` helper to enumerate a table's top-level keys

`table_keys(doc, path)` returns the top-level keys of a standard or inline table in source order, without pattern-matching the table value and unwrapping each entry's key path by hand. Dotted keys and subtables collapse to their first segment, deduplicated. Missing paths yield `KeyNotFound`; non-table values yield `WrongType`.


#### Security

##### Generate and attest a CycloneDX SBOM during release

The release workflow now runs `licence_audit sbom` to produce a reproducible CycloneDX 1.6 SBOM, signs a SBOM attestation for the release source archive via `actions/attest`, and uploads both the SBOM and source archive to the GitHub Release.


## v1.0.0 - 2026-05-30


#### MajorRelease

##### Initial 1.0.0 stable release

Tomlet is ready for its first stable release as a Gleam library for parsing, editing, and writing TOML while preserving comments, key order, and formatting.


#### Added

##### Round-tripping TOML parser and writer for Gleam

Tomlet parses TOML 1.0.0 into an opaque document and writes it back out with comments, key order, and surrounding formatting preserved. It validates input as UTF-8 and rejects spec-forbidden bytes, including misplaced byte-order marks and control characters in comments. Typed accessors read common value types, and checked edit helpers set string, integer, boolean, and float values, remove values, and insert standalone comments. Edits that cannot be applied safely — unsupported structural values or conflicting writes — are rejected rather than corrupting the document, and every operation reports stable, typed parse and edit errors.

##### Public `tomlet.get` API for reading any TOML value through `tomlet.Value`

##### Typed date, time, and date-time accessors

`get_date`, `get_time`, and `get_datetime` read the opaque `Date`, `Time`, and `DateTime` values, reporting failures through `GetError`.

##### Edit support for dates, times, arrays, inline tables, and arrays of tables

`date_from_string`, `time_from_string`, and `datetime_from_string` validate their input and produce the opaque `Date`, `Time`, and `DateTime` values, reporting invalid lexical forms as a `FormatError`. The setters `set_date`, `set_time`, `set_datetime`, `set_array`, and `set_inline_table` write these values at a key path, and `append_array_of_tables` appends a table to an array of tables, creating the array on first use.
