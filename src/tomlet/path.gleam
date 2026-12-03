//// Internal module -- not part of Tomlet's public API.
////
//// This module may change without notice. Use the top-level `tomlet` module
//// for supported parsing, reading, editing, and writing APIs.

import gleam/bool
import gleam/list
import gleam/option.{None, Some}
import tomlet/ast
import tomlet/key as key_utils

pub fn get(table: ast.Table, path: List(String)) -> Result(ast.Value, Nil) {
  let ast.Table(entries: entries, header: _) = table
  case
    list.drop_while(entries, fn(entry) {
      case entry {
        ast.TableHeader(ast.Header(key:, kind: ast.ArrayOfTablesHeader, ..)) ->
          key_utils.to_strings(key) != path
        _ -> True
      }
    })
  {
    [ast.TableHeader(header), ..rest] -> {
      let #(tables, _) = take_array_tables(header, rest)
      Ok(ast.ArrayOfTables(tables))
    }
    _ -> scan_entries(entries, [], path)
  }
}

fn scan_entries(
  entries: List(ast.Entry),
  active_table: List(String),
  target: List(String),
) -> Result(ast.Value, Nil) {
  case entries {
    [] -> Error(Nil)
    [entry, ..rest] ->
      case entry {
        ast.TableHeader(ast.Header(key: key, kind: ast.StandardTable, trivia: _)) ->
          scan_entries(rest, key_utils.to_strings(key), target)
        ast.TableHeader(ast.Header(
          key: key,
          kind: ast.ArrayOfTablesHeader,
          trivia: _,
        )) -> scan_entries(rest, key_utils.to_strings(key), target)
        ast.KeyValue(key: key, value: value, ..) ->
          scan_key_value(key, value, rest, active_table, target)
        _ -> scan_entries(rest, active_table, target)
      }
  }
}

fn scan_key_value(
  key: ast.Key,
  value: ast.Value,
  rest: List(ast.Entry),
  active_table: List(String),
  target: List(String),
) -> Result(ast.Value, Nil) {
  let full_key = list.append(active_table, key_utils.to_strings(key))
  use <- bool.guard(when: full_key == target, return: Ok(value))
  case value {
    ast.InlineTable(inline_entries, source_text: _) ->
      case scan_inline_entries(inline_entries, full_key, target) {
        Ok(found) -> Ok(found)
        Error(Nil) -> scan_entries(rest, active_table, target)
      }
    _ -> scan_entries(rest, active_table, target)
  }
}

fn scan_inline_entries(
  entries: List(ast.InlineTableEntry),
  active_path: List(String),
  target: List(String),
) -> Result(ast.Value, Nil) {
  case entries {
    [] -> Error(Nil)
    [ast.InlineTableEntry(key: key, value: value, ..), ..rest] ->
      scan_inline_entry(key, value, rest, active_path, target)
  }
}

fn scan_inline_entry(
  key: ast.Key,
  value: ast.Value,
  rest: List(ast.InlineTableEntry),
  active_path: List(String),
  target: List(String),
) -> Result(ast.Value, Nil) {
  let full_key = list.append(active_path, key_utils.to_strings(key))
  use <- bool.guard(when: full_key == target, return: Ok(value))
  case value {
    ast.InlineTable(nested_entries, source_text: _) ->
      case scan_inline_entries(nested_entries, full_key, target) {
        Ok(found) -> Ok(found)
        Error(Nil) -> scan_inline_entries(rest, active_path, target)
      }
    _ -> scan_inline_entries(rest, active_path, target)
  }
}

// Keep descendant sections with the latest record, even when an unrelated
// section intervenes. Return the other sections for the enclosing table.
pub fn take_array_tables(
  first: ast.Header,
  entries: List(ast.Entry),
) -> #(List(ast.Table), List(ast.Entry)) {
  collect_array_tables_loop(
    entries,
    key_utils.to_strings(first.key),
    ast.Table([], Some(first)),
    True,
    [],
    [],
  )
}

fn collect_array_tables_loop(
  entries: List(ast.Entry),
  target: List(String),
  current: ast.Table,
  active: Bool,
  tables: List(ast.Table),
  other: List(ast.Entry),
) -> #(List(ast.Table), List(ast.Entry)) {
  case entries {
    [] -> #(
      list.reverse(finish_array_table(current, tables)),
      list.reverse(other),
    )
    [ast.TableHeader(header) as entry, ..rest] -> {
      let key = key_utils.to_strings(header.key)
      let next_record = key == target && header.kind == ast.ArrayOfTablesHeader
      let child = key != target && key_utils.starts_with(key, target)
      let ends_record =
        key_utils.starts_with(target, key)
        && { header.kind == ast.ArrayOfTablesHeader || key == target }
      case next_record, child && current.header != None, ends_record {
        True, _, _ ->
          collect_array_tables_loop(
            rest,
            target,
            ast.Table([], Some(header)),
            True,
            finish_array_table(current, tables),
            other,
          )
        False, True, _ -> {
          let relative =
            ast.Key(list.drop(header.key.segments, list.length(target)))
          let entry = ast.TableHeader(ast.Header(..header, key: relative))
          collect_array_tables_loop(
            rest,
            target,
            ast.Table(..current, entries: [entry, ..current.entries]),
            True,
            tables,
            other,
          )
        }
        False, False, True -> {
          // A new enclosing array record cannot resume this child record.
          collect_array_tables_loop(
            rest,
            target,
            ast.Table([], None),
            False,
            finish_array_table(current, tables),
            [entry, ..other],
          )
        }
        False, False, False ->
          collect_array_tables_loop(rest, target, current, False, tables, [
            entry,
            ..other
          ])
      }
    }
    [entry, ..rest] ->
      case active {
        True ->
          collect_array_tables_loop(
            rest,
            target,
            ast.Table(..current, entries: [entry, ..current.entries]),
            True,
            tables,
            other,
          )
        False ->
          collect_array_tables_loop(rest, target, current, False, tables, [
            entry,
            ..other
          ])
      }
  }
}

fn finish_array_table(
  current: ast.Table,
  tables: List(ast.Table),
) -> List(ast.Table) {
  case current.header {
    Some(_) -> [
      ast.Table(..current, entries: list.reverse(current.entries)),
      ..tables
    ]
    None -> tables
  }
}
