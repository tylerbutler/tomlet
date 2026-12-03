import gleam/bool
import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/string
import qcheck
import tom
import tomlet

type TableStyle {
  Headers
  ImplicitHeaders
  Dotted
  Inline
}

fn config() -> qcheck.Config {
  qcheck.config(test_count: 1000, max_retries: 1, seed: qcheck.seed(78))
}

fn key_generator() -> qcheck.Generator(String) {
  qcheck.from_generators(qcheck.return("x"), [
    qcheck.return("y"),
    qcheck.return("a.b"),
    qcheck.return("has space"),
    qcheck.return(""),
    qcheck.return("\u{2603}"),
  ])
}

fn scalar_generator() -> qcheck.Generator(tom.Toml) {
  qcheck.from_generators(qcheck.map(qcheck.bounded_int(-20, 20), tom.Int), [
    qcheck.map(qcheck.bool(), tom.Bool),
    qcheck.return(tom.String("quoted \"\\# = {}, []\ntext")),
  ])
}

fn value_generator(depth: Int) -> qcheck.Generator(tom.Toml) {
  let element = case depth {
    0 -> scalar_generator()
    _ -> value_generator(depth - 1)
  }
  let leaf =
    qcheck.from_generators(scalar_generator(), [
      qcheck.generic_list(element, qcheck.bounded_int(0, 3))
      |> qcheck.map(tom.Array),
    ])
  case depth {
    0 -> leaf
    _ -> qcheck.from_generators(leaf, [table_generator(depth - 1)])
  }
}

fn table_generator(depth: Int) -> qcheck.Generator(tom.Toml) {
  qcheck.generic_dict(
    key_generator(),
    value_generator(depth),
    qcheck.bounded_int(0, 3),
  )
  |> qcheck.map(tom.Table)
}

fn array_record_generator() -> qcheck.Generator(Dict(String, tom.Toml)) {
  use #(id, metadata, children) <- qcheck.map(qcheck.tuple3(
    qcheck.bounded_int(-20, 20),
    table_generator(2),
    qcheck.generic_list(table_generator(1), qcheck.bounded_int(1, 2)),
  ))
  let children =
    list.map(children, fn(child) {
      let assert tom.Table(fields) = child
      fields
    })
  dict.from_list([
    #("id", tom.Int(id)),
    #("meta", metadata),
    #("children", tom.ArrayOfTables(children)),
  ])
}

fn style_generator() -> qcheck.Generator(TableStyle) {
  qcheck.from_generators(qcheck.return(Headers), [
    qcheck.return(Dotted),
    qcheck.return(Inline),
    qcheck.return(ImplicitHeaders),
  ])
}

fn quote(text: String) -> String {
  "\""
  <> {
    text
    |> string.replace("\\", "\\\\")
    |> string.replace("\"", "\\\"")
    |> string.replace("\n", "\\n")
  }
  <> "\""
}

fn key_text(path: List(String)) -> String {
  path |> list.map(quote) |> string.join(".")
}

fn entries(table: Dict(String, tom.Toml)) -> List(#(String, tom.Toml)) {
  table
  |> dict.to_list
  |> list.sort(fn(left, right) { string.compare(left.0, right.0) })
}

// Generate only a small TOML 1.0 subset so tom is an independent semantic oracle.
fn inline_value(value: tom.Toml, dotted: Bool) -> String {
  case value {
    tom.Int(number) -> int.to_string(number)
    tom.Bool(True) -> "true"
    tom.Bool(False) -> "false"
    tom.String(text) -> quote(text)
    tom.Array(items) ->
      "[" <> string.join(list.map(items, inline_value(_, dotted)), ", ") <> "]"
    tom.Table(table) -> {
      let fields = case dotted {
        True -> dotted_entries(table, [])
        False -> list.map(entries(table), fn(entry) { #([entry.0], entry.1) })
      }
      "{ "
      <> string.join(
        list.map(fields, fn(entry) {
          key_text(entry.0) <> " = " <> inline_value(entry.1, dotted)
        }),
        ", ",
      )
      <> " }"
    }
    _ -> panic as "Value outside the generated TOML subset"
  }
}

fn dotted_entries(
  table: Dict(String, tom.Toml),
  parent: List(String),
) -> List(#(List(String), tom.Toml)) {
  let empty = dict.new()
  entries(table)
  |> list.flat_map(fn(entry) {
    let path = list.append(parent, [entry.0])
    case entry.1 {
      tom.Table(children) if children != empty -> dotted_entries(children, path)
      value -> [#(path, value)]
    }
  })
}

fn render_section(
  table: Dict(String, tom.Toml),
  path: List(String),
  implicit: Bool,
) -> String {
  let only_children =
    dict.size(table) > 0
    && list.all(dict.values(table), fn(value) {
      case value {
        tom.Table(_) | tom.ArrayOfTables(_) -> True
        _ -> False
      }
    })
  let header = case path, implicit && only_children {
    [], _ | _, True -> ""
    _, False -> "[" <> key_text(path) <> "]\n"
  }
  header <> render_body(table, path, implicit)
}

fn render_body(
  table: Dict(String, tom.Toml),
  path: List(String),
  implicit: Bool,
) -> String {
  let fields =
    entries(table)
    |> list.filter_map(fn(entry) {
      case entry.1 {
        tom.Table(_) | tom.ArrayOfTables(_) -> Error(Nil)
        value ->
          Ok(quote(entry.0) <> " = " <> inline_value(value, False) <> "\n")
      }
    })
    |> string.concat
  let children =
    entries(table)
    |> list.filter_map(fn(entry) {
      case entry.1 {
        tom.Table(children) ->
          Ok(render_section(children, list.append(path, [entry.0]), implicit))
        tom.ArrayOfTables(records) -> {
          let path = list.append(path, [entry.0])
          Ok(
            records
            |> list.map(fn(record) {
              "[["
              <> key_text(path)
              <> "]]\n"
              <> render_body(record, path, implicit)
            })
            |> string.concat,
          )
        }
        _ -> Error(Nil)
      }
    })
    |> string.concat
  fields <> children
}

fn render(value: tom.Toml, style: TableStyle, crlf: Bool) -> String {
  let assert tom.Table(table) = value
  let text =
    "# generated\n"
    <> case style {
      Headers -> render_section(table, [], False)
      ImplicitHeaders -> render_section(table, [], True)
      Dotted ->
        dotted_entries(table, [])
        |> list.map(fn(entry) {
          key_text(entry.0) <> " = " <> inline_value(entry.1, True) <> "\n"
        })
        |> string.concat
      Inline ->
        entries(table)
        |> list.map(fn(entry) {
          quote(entry.0) <> " = " <> inline_value(entry.1, False) <> "\n"
        })
        |> string.concat
    }
  case crlf {
    True -> string.replace(text, "\n", "\r\n")
    False -> text
  }
}

fn normalize(value: tom.Toml) -> tom.Toml {
  case value {
    tom.Table(table) | tom.InlineTable(table) ->
      tom.Table(dict.map_values(table, fn(_, value) { normalize(value) }))
    tom.Array(items) -> tom.Array(list.map(items, normalize))
    tom.ArrayOfTables(records) ->
      tom.ArrayOfTables(
        list.map(records, fn(record) {
          dict.map_values(record, fn(_, value) { normalize(value) })
        }),
      )
    _ -> value
  }
}

fn parsed_model(source: String) -> tom.Toml {
  let assert Ok(_) = tomlet.parse(source)
  // tom rejects parent headers after their children. Order parents first;
  // this generated subset has no multiline literals or arrays of tables.
  let #(sections, last) =
    source
    |> string.replace("\r\n", "\n")
    |> string.split("\n")
    |> list.fold(#([], ""), fn(acc, line) {
      case string.starts_with(line, "[") {
        True -> #([acc.1, ..acc.0], line <> "\n")
        False -> #(acc.0, acc.1 <> line <> "\n")
      }
    })
  let ordered =
    [last, ..sections]
    |> list.sort(fn(left, right) {
      int.compare(section_header_depth(left), section_header_depth(right))
    })
    |> string.concat
  let assert Ok(table) = tom.parse(ordered)
  normalize(tom.Table(table))
}

fn section_header_depth(section: String) -> Int {
  use <- bool.guard(when: !string.starts_with(section, "["), return: 0)
  let assert [header, ..] = string.split(section, "\n")
  let assert Ok(table) = tom.parse(header <> "\n")
  table_depth(table)
}

fn table_depth(table: Dict(String, tom.Toml)) -> Int {
  case dict.values(table) {
    [tom.Table(child)] -> 1 + table_depth(child)
    _ -> 0
  }
}

fn parsed_record_model(source: String) -> tom.Toml {
  let assert Ok(_) = tomlet.parse(source)
  let assert Ok(table) = tom.parse(string.replace(source, "\r\n", "\n"))
  normalize(tom.Table(table))
}

fn reference_merge(
  base: tom.Toml,
  over: tom.Toml,
  arrays: tomlet.ArrayStrategy,
) -> tom.Toml {
  case base, over, arrays {
    tom.Table(base), tom.Table(over), _ ->
      tom.Table(
        dict.combine(base, over, fn(left, right) {
          reference_merge(left, right, arrays)
        }),
      )
    tom.Array(base), tom.Array(over), tomlet.AppendArrays ->
      tom.Array(list.append(base, over))
    tom.ArrayOfTables(base), tom.ArrayOfTables(over), tomlet.AppendArrays ->
      tom.ArrayOfTables(list.append(base, over))
    _, _, _ -> over
  }
}

fn conflict_paths(
  base: tom.Toml,
  over: tom.Toml,
  path: List(String),
) -> List(List(String)) {
  case base, over {
    tom.Table(base), tom.Table(over) ->
      dict.to_list(over)
      |> list.flat_map(fn(entry) {
        case dict.get(base, entry.0) {
          Ok(value) ->
            conflict_paths(value, entry.1, list.append(path, [entry.0]))
          Error(Nil) -> []
        }
      })
    tom.Table(_), _ | _, tom.Table(_) -> [path]
    _, _ -> []
  }
}

fn options(
  arrays: tomlet.ArrayStrategy,
  conflicts: tomlet.ConflictStrategy,
) -> tomlet.MergeOptions {
  tomlet.merge_options()
  |> tomlet.merge_arrays(arrays)
  |> tomlet.merge_type_conflicts(conflicts)
}

pub fn document_merges_match_reference_and_reparse_test() -> Nil {
  let generator =
    qcheck.tuple5(
      table_generator(2),
      table_generator(2),
      style_generator(),
      style_generator(),
      qcheck.bool(),
    )
  use #(base, over, base_style, over_style, crlf) <- qcheck.run(
    config(),
    generator,
  )
  let base_source = render(base, base_style, crlf)
  let over_source = render(over, over_style, !crlf)
  assert parsed_model(base_source) == base
  assert parsed_model(over_source) == over
  let assert Ok(base_doc) = tomlet.parse(base_source)
  let assert Ok(over_doc) = tomlet.parse(over_source)
  let conflicts = conflict_paths(base, over, [])
  list.each([tomlet.ReplaceArrays, tomlet.AppendArrays], fn(arrays) {
    list.each([tomlet.OverlayWins, tomlet.RejectConflict], fn(strategy) {
      let result =
        tomlet.merge_with(base_doc, over_doc, options(arrays, strategy))
      case strategy == tomlet.RejectConflict && conflicts != [] {
        True -> {
          let assert Error(tomlet.MergeTypeConflict(path)) = result
          assert list.contains(conflicts, path)
        }
        False -> {
          let assert Ok(doc) = result
          let source = tomlet.to_string(doc)
          let assert Ok(reparsed) = tomlet.parse(source)
          assert parsed_model(source) == reference_merge(base, over, arrays)
          assert tomlet.to_dynamic(doc) == tomlet.to_dynamic(reparsed)
          assert !crlf
            || !string.contains(string.replace(source, "\r\n", ""), "\n")
          assert crlf || !string.contains(source, "\r\n")
        }
      }
    })
  })
  let assert Ok(empty) = tomlet.parse("")
  let assert Ok(unchanged) = tomlet.merge(base_doc, empty)
  assert tomlet.to_string(unchanged) == base_source
}

pub fn merged_inline_values_remain_writable_test() -> Nil {
  let generator =
    qcheck.tuple4(
      table_generator(2),
      table_generator(2),
      qcheck.bool(),
      qcheck.bool(),
    )
  use #(base, over, base_dotted, over_dotted) <- qcheck.run(config(), generator)
  let assert Ok(base_value) =
    tomlet.parse_value(inline_value(base, base_dotted))
  let assert Ok(over_value) =
    tomlet.parse_value(inline_value(over, over_dotted))
  let conflicts = conflict_paths(base, over, [])
  list.each([tomlet.ReplaceArrays, tomlet.AppendArrays], fn(arrays) {
    list.each([tomlet.OverlayWins, tomlet.RejectConflict], fn(strategy) {
      let result =
        tomlet.merge_values_with(
          base_value,
          over_value,
          options(arrays, strategy),
        )
      case strategy == tomlet.RejectConflict && conflicts != [] {
        True -> {
          let assert Error(tomlet.MergeTypeConflict(path)) = result
          assert list.contains(conflicts, path)
        }
        False -> {
          let assert Ok(tomlet.InlineTableValue(entries)) = result
          let assert Ok(doc) =
            tomlet.set_inline_table(tomlet.new(), ["value"], entries)
          let source = tomlet.to_string(doc)
          let assert Ok(_) = tomlet.parse(source)
          assert parsed_model(source)
            == tom.Table(
              dict.from_list([#("value", reference_merge(base, over, arrays))]),
            )
        }
      }
    })
  })
}

pub fn merged_record_values_match_generated_records_test() -> Nil {
  let children =
    qcheck.generic_list(qcheck.bounded_int(-20, 20), qcheck.bounded_int(1, 3))
  use records <- qcheck.run(
    config(),
    qcheck.generic_list(children, qcheck.bounded_int(1, 4)),
  )
  let source =
    records
    |> list.index_map(fn(ids, index) {
      let id = int.to_string(index)
      "[[parent.workers]]\nid = "
      <> id
      <> "\n[unrelated."
      <> id
      <> "]\n"
      <> string.concat(
        list.map(ids, fn(child) {
          "[[parent.workers.children]]\nid = " <> int.to_string(child) <> "\n"
        }),
      )
    })
    |> string.concat
  let assert Ok(doc) = tomlet.parse(source)
  let assert Ok(parent) = tomlet.get(doc, ["parent"])
  let merged = tomlet.merge_values(parent, tomlet.StandardTableValue([]))
  let expected =
    list.index_map(records, fn(ids, index) {
      let children = list.map(ids, fn(id) { [#(["id"], tomlet.IntValue(id))] })
      [
        #(["id"], tomlet.IntValue(index)),
        #(["children"], tomlet.ArrayOfTablesValue(children)),
      ]
    })
  assert tomlet.value_get(merged, ["workers"])
    == Ok(tomlet.ArrayOfTablesValue(expected))
}

pub fn merged_header_values_are_writable_inside_inline_tables_test() -> Nil {
  use #(base, child, key) <- qcheck.run(
    config(),
    qcheck.tuple3(table_generator(1), table_generator(2), key_generator()),
  )
  let assert Ok(inline) = tomlet.parse_value(inline_value(base, False))
  let assert tom.Table(fields) = child
  let assert Ok(source) = tomlet.parse(render_section(fields, ["child"], False))
  let assert Ok(standard) = tomlet.get(source, ["child"])
  let overlay = tomlet.StandardTableValue([#([key], standard)])
  let assert tomlet.InlineTableValue(entries) =
    tomlet.merge_values(inline, overlay)
  let assert Ok(doc) = tomlet.set_inline_table(tomlet.new(), ["value"], entries)
  let assert tom.Table(written) = parsed_model(tomlet.to_string(doc))
  let expected =
    reference_merge(
      base,
      tom.Table(dict.from_list([#(key, child)])),
      tomlet.ReplaceArrays,
    )
  assert dict.get(written, "value") == Ok(expected)
}

pub fn merged_comments_stay_with_their_entries_test() -> Nil {
  use #(key, inline, array_header, crlf) <- qcheck.run(
    config(),
    qcheck.tuple4(key_generator(), qcheck.bool(), qcheck.bool(), qcheck.bool()),
  )
  let eol = case crlf {
    True -> "\r\n"
    False -> "\n"
  }
  let section = case inline {
    True -> "destination = {}"
    False -> "[destination]"
  }
  let header =
    case array_header {
      True -> "[[retained]]"
      False -> "[retained]"
    }
    <> " # keep header"
  let field = quote(key)
  let leading = "# before " <> field
  let trailing = "# on " <> field
  let assert Ok(base) = tomlet.parse(section <> eol <> header <> eol)
  let assert Ok(over) =
    tomlet.parse(
      "[destination]\n"
      <> leading
      <> "\n"
      <> field
      <> " = 7 "
      <> trailing
      <> "\n",
    )
  let assert Ok(doc) = tomlet.merge(base, over)
  let output = tomlet.to_string(doc)
  let assert Ok(reparsed) = tomlet.parse_with(output, tomlet.Toml10)
  assert tomlet.get_int(reparsed, ["destination", key]) == Ok(7)
  assert list.contains(string.split(output, eol), header)
  let expected = case inline {
    True -> leading <> eol <> trailing <> eol <> "destination ="
    False -> leading <> eol <> field <> " = 7 " <> trailing <> eol
  }
  assert string.contains(output, expected)
}

pub fn merged_keys_keep_spelling_on_insert_and_overwrite_test() -> Nil {
  let escapes =
    qcheck.from_generators(qcheck.return(#("\n", "\\n", "\\u000A")), [
      qcheck.return(#("\r", "\\r", "\\u000D")),
      qcheck.return(#("\n", "\\n", "\\U0000000a")),
      qcheck.return(#("\r", "\\r", "\\U0000000d")),
    ])
  use #(#(decoded, short, long), reverse, inline, scope) <- qcheck.run(
    config(),
    qcheck.tuple4(escapes, qcheck.bool(), qcheck.bool(), key_generator()),
  )
  let #(original, alternative) = case reverse {
    True -> #(long, short)
    False -> #(short, long)
  }
  let existing = "\"old" <> original <> "\""
  let overwrite = "\"old" <> alternative <> "\""
  let inserted = "\"new" <> alternative <> "\""
  let header = "[" <> quote(scope) <> "]\n"
  let base_source = case inline {
    True -> quote(scope) <> " = { " <> existing <> " = 0 }\n"
    False -> header <> existing <> " = 0\n"
  }
  let assert Ok(base) = tomlet.parse(base_source)
  let assert Ok(over) =
    tomlet.parse(header <> overwrite <> " = 1\n" <> inserted <> " = 2\n")
  let assert Ok(doc) = tomlet.merge(base, over)
  let output = tomlet.to_string(doc)
  let assert Ok(reparsed) = tomlet.parse(output)
  assert tomlet.get_int(reparsed, [scope, "old" <> decoded]) == Ok(1)
  assert tomlet.get_int(reparsed, [scope, "new" <> decoded]) == Ok(2)
  assert string.contains(output, existing)
  assert string.contains(output, inserted)
}

pub fn layered_merges_remain_editable_test() -> Nil {
  let generator =
    qcheck.tuple5(
      table_generator(2),
      table_generator(2),
      table_generator(2),
      qcheck.bool(),
      qcheck.bounded_int(-20, 20),
    )
  use #(base, middle, over, append, added) <- qcheck.run(config(), generator)
  let arrays = case append {
    True -> tomlet.AppendArrays
    False -> tomlet.ReplaceArrays
  }
  let docs =
    [#(base, ImplicitHeaders), #(middle, Dotted), #(over, Inline)]
    |> list.map(fn(layer) {
      let assert Ok(doc) = tomlet.parse(render(layer.0, layer.1, True))
      doc
    })
  let assert Ok(doc) =
    tomlet.merge_all_with(docs, options(arrays, tomlet.OverlayWins))
  let expected =
    reference_merge(reference_merge(base, middle, arrays), over, arrays)
  let assert tom.Table(expected_table) = expected
  let assert Ok(edited) = tomlet.set_int(doc, ["after merge"], added)
  assert parsed_model(tomlet.to_string(edited))
    == tom.Table(dict.insert(expected_table, "after merge", tom.Int(added)))
  let assert Ok(removed) = tomlet.remove(edited, ["after merge"])
  assert parsed_model(tomlet.to_string(removed)) == expected
}

pub fn array_table_merges_preserve_nested_records_test() -> Nil {
  let records =
    qcheck.generic_list(array_record_generator(), qcheck.bounded_int(1, 3))
    |> qcheck.map(tom.ArrayOfTables)
  let inline_records =
    qcheck.generic_list(table_generator(2), qcheck.bounded_int(0, 3))
    |> qcheck.map(tom.Array)
  let generator =
    qcheck.tuple5(
      records,
      records,
      inline_records,
      key_generator(),
      qcheck.bool(),
    )
  use #(base, over, inline, key, nested) <- qcheck.run(config(), generator)
  let document = fn(value) {
    let table = tom.Table(dict.from_list([#(key, value)]))
    case nested {
      True -> tom.Table(dict.from_list([#("parent", table)]))
      False -> table
    }
  }
  list.each([#(base, over), #(inline, over), #(base, inline)], fn(pair) {
    let base_model = document(pair.0)
    let over_model = document(pair.1)
    let base_source = render(base_model, ImplicitHeaders, True)
    let over_source = render(over_model, ImplicitHeaders, False)
    assert parsed_record_model(base_source) == base_model
    assert parsed_record_model(over_source) == over_model
    let assert Ok(base_doc) = tomlet.parse(base_source)
    let assert Ok(over_doc) = tomlet.parse(over_source)
    list.each([tomlet.ReplaceArrays, tomlet.AppendArrays], fn(arrays) {
      list.each([tomlet.OverlayWins, tomlet.RejectConflict], fn(conflicts) {
        let assert Ok(doc) =
          tomlet.merge_with(base_doc, over_doc, options(arrays, conflicts))
        let source = tomlet.to_string(doc)
        assert parsed_record_model(source)
          == reference_merge(base_model, over_model, arrays)
      })
    })
  })
}

pub fn implicit_parent_merges_match_reference_test() -> Nil {
  let overlay =
    qcheck.from_generators(scalar_generator(), [
      table_generator(2),
      qcheck.generic_list(array_record_generator(), qcheck.bounded_int(1, 2))
        |> qcheck.map(tom.ArrayOfTables),
    ])
  let generator =
    qcheck.tuple4(table_generator(2), overlay, qcheck.bool(), qcheck.bool())
  use #(child, over, nested, crlf) <- qcheck.run(config(), generator)
  let wrap = fn(value) {
    let value = case nested {
      True -> tom.Table(dict.from_list([#("parent", value)]))
      False -> value
    }
    tom.Table(dict.from_list([#("a", value)]))
  }
  let base =
    wrap(
      tom.Table(
        dict.from_list([
          #("empty", tom.Table(dict.new())),
          #("child", child),
        ]),
      ),
    )
  let over_model = wrap(over)
  let base_source = render(base, ImplicitHeaders, crlf)
  let over_source = case over {
    tom.ArrayOfTables(_) -> render(over_model, ImplicitHeaders, !crlf)
    _ -> render(over_model, Inline, !crlf)
  }
  assert parsed_record_model(base_source) == base
  assert parsed_record_model(over_source) == over_model
  let read_output = case over {
    tom.Table(_) -> parsed_model
    _ -> parsed_record_model
  }
  let assert Ok(base_doc) = tomlet.parse(base_source)
  let assert Ok(over_doc) = tomlet.parse(over_source)
  let conflicts = conflict_paths(base, over_model, [])
  list.each([tomlet.ReplaceArrays, tomlet.AppendArrays], fn(arrays) {
    list.each([tomlet.OverlayWins, tomlet.RejectConflict], fn(strategy) {
      let result =
        tomlet.merge_with(base_doc, over_doc, options(arrays, strategy))
      case strategy == tomlet.RejectConflict && conflicts != [] {
        True -> {
          let assert Error(tomlet.MergeTypeConflict(path)) = result
          assert list.contains(conflicts, path)
        }
        False -> {
          let assert Ok(doc) = result
          assert read_output(tomlet.to_string(doc))
            == reference_merge(base, over_model, arrays)
        }
      }
    })
  })
}
