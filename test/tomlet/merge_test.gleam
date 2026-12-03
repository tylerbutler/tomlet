import gleam/list
import gleam/string
import gleeunit
import tom
import tomlet

pub fn main() -> Nil {
  gleeunit.main()
}

fn parse(text: String) -> tomlet.Document {
  let assert Ok(doc) = tomlet.parse(text)
  doc
}

fn merged(base: String, over: String) -> String {
  let assert Ok(doc) = tomlet.merge(parse(base), parse(over))
  tomlet.to_string(doc)
}

fn merged_with(
  base: String,
  over: String,
  options: tomlet.MergeOptions,
) -> Result(String, tomlet.MergeError) {
  case tomlet.merge_with(parse(base), parse(over), options) {
    Ok(doc) -> Ok(tomlet.to_string(doc))
    Error(error) -> Error(error)
  }
}

fn assert_valid(text: String) -> Nil {
  let assert Ok(_) = tomlet.parse(text)
  Nil
}

fn appending() -> tomlet.MergeOptions {
  tomlet.merge_options() |> tomlet.merge_arrays(tomlet.AppendArrays)
}

fn rejecting() -> tomlet.MergeOptions {
  tomlet.merge_options() |> tomlet.merge_type_conflicts(tomlet.RejectConflict)
}

// ---- merge: basics ----

pub fn merge_overrides_nested_value_and_keeps_siblings_test() -> Nil {
  let out =
    merged(
      "# base\n[sun]\ntemp = \"hot\" # degrees\nradius = \"really big\"\n",
      "[sun]\ntemp = \"cool\"\n",
    )
  assert out
    == "# base\n[sun]\ntemp = \"cool\" # degrees\nradius = \"really big\"\n"
  Nil
}

pub fn merge_with_empty_overlay_keeps_base_source_test() -> Nil {
  let base = "a  =  1   # spaced\n"
  assert merged(base, "") == base
  Nil
}

pub fn merge_into_empty_base_test() -> Nil {
  let out = merged("", "[sun]\ntemp = \"cool\"\n")
  assert_valid(out)
  let assert Ok("cool") = tomlet.get_string(parse(out), ["sun", "temp"])
  Nil
}

pub fn merge_keeps_overlay_lexical_form_test() -> Nil {
  assert merged("n = 1\ns = \"a\"\n", "n = 0xff\ns = 'lit'\n")
    == "n = 0xff\ns = 'lit'\n"
  Nil
}

pub fn merge_adds_new_root_key_before_tables_test() -> Nil {
  assert merged("a = 1\n\n[t]\nx = 1\n", "b = 2\n")
    == "a = 1\nb = 2\n\n[t]\nx = 1\n"
  Nil
}

pub fn merge_adds_new_key_before_next_table_comments_test() -> Nil {
  let out =
    merged("[a]\nx = 1\n\n# about b\n[b]\ny = 2\n", "[a]\n# zed\nz = 3\n")
  assert out == "[a]\nx = 1\n# zed\nz = 3\n\n# about b\n[b]\ny = 2\n"
  Nil
}

pub fn merge_adds_new_key_to_existing_table_test() -> Nil {
  let out = merged("[sun]\ntemp = \"hot\"\n", "[sun]\nradius = 5\n")
  assert out == "[sun]\ntemp = \"hot\"\nradius = 5\n"
  Nil
}

pub fn merge_appends_new_table_with_comments_test() -> Nil {
  let out =
    merged("a = 1\n", "# the moon\n[moon]\n# how cold\ntemp = \"cold\" # brr\n")
  assert out
    == "a = 1\n\n# the moon\n[moon]\n# how cold\ntemp = \"cold\" # brr\n"
  Nil
}

pub fn merge_new_key_keeps_overlay_comments_test() -> Nil {
  let out =
    merged("[sun]\ntemp = \"hot\"\n", "[sun]\n# size\nradius = 5 # km\n")
  assert out == "[sun]\ntemp = \"hot\"\n# size\nradius = 5 # km\n"
  Nil
}

pub fn merge_dotted_overlay_key_into_standard_table_test() -> Nil {
  let out = merged("[sun]\ntemp = \"hot\"\n", "sun.temp = \"cool\"\n")
  assert out == "[sun]\ntemp = \"cool\"\n"
  Nil
}

pub fn merge_standard_overlay_into_inline_base_test() -> Nil {
  let out =
    merged(
      "sun = { temp = \"hot\", radius = \"big\" }\n",
      "[sun]\ntemp = \"cool\"\nage = 4\n",
    )
  assert_valid(out)
  let doc = parse(out)
  let assert Ok("cool") = tomlet.get_string(doc, ["sun", "temp"])
  let assert Ok("big") = tomlet.get_string(doc, ["sun", "radius"])
  let assert Ok(4) = tomlet.get_int(doc, ["sun", "age"])
  assert out == "sun = { temp = \"cool\", radius = \"big\", age = 4 }\n"
  Nil
}

pub fn merge_inline_overlay_into_standard_base_test() -> Nil {
  let out =
    merged(
      "[sun]\ntemp = \"hot\"\nradius = \"big\"\n",
      "sun = { temp = \"cool\" }\n",
    )
  assert out == "[sun]\ntemp = \"cool\"\nradius = \"big\"\n"
  Nil
}

pub fn merge_inline_overlay_into_inline_base_test() -> Nil {
  let out =
    merged(
      "sun = { temp = \"hot\", core = { iron = true } }\n",
      "sun = { core = { nickel = true } }\n",
    )
  assert_valid(out)
  let doc = parse(out)
  let assert Ok(True) = tomlet.get_bool(doc, ["sun", "core", "iron"])
  let assert Ok(True) = tomlet.get_bool(doc, ["sun", "core", "nickel"])
  let assert Ok("hot") = tomlet.get_string(doc, ["sun", "temp"])
  Nil
}

pub fn merge_new_inline_table_keeps_overlay_source_test() -> Nil {
  assert merged("a = 1\n", "moon = {temp='cold'}\n")
    == "a = 1\nmoon = {temp='cold'}\n"
  Nil
}

pub fn merge_deeply_nested_tables_test() -> Nil {
  let out =
    merged(
      "[a]\nx = 1\n[a.b]\ny = 2\n[a.b.c]\nz = 3\n",
      "[a.b.c]\nz = 30\nw = 4\n[a.b.d]\nv = 5\n",
    )
  assert_valid(out)
  let doc = parse(out)
  let assert Ok(1) = tomlet.get_int(doc, ["a", "x"])
  let assert Ok(2) = tomlet.get_int(doc, ["a", "b", "y"])
  let assert Ok(30) = tomlet.get_int(doc, ["a", "b", "c", "z"])
  let assert Ok(4) = tomlet.get_int(doc, ["a", "b", "c", "w"])
  let assert Ok(5) = tomlet.get_int(doc, ["a", "b", "d", "v"])
  Nil
}

pub fn merge_new_table_under_dotted_base_parent_test() -> Nil {
  let out = merged("a.b = 1\n", "[a.c]\nd = 2\n")
  assert_valid(out)
  let doc = parse(out)
  let assert Ok(1) = tomlet.get_int(doc, ["a", "b"])
  let assert Ok(2) = tomlet.get_int(doc, ["a", "c", "d"])
  Nil
}

pub fn merge_new_table_under_inline_base_parent_test() -> Nil {
  let out = merged("a = { b = 1 }\n", "[a.c]\nd = 2\n")
  assert_valid(out)
  let doc = parse(out)
  let assert Ok(1) = tomlet.get_int(doc, ["a", "b"])
  let assert Ok(2) = tomlet.get_int(doc, ["a", "c", "d"])
  Nil
}

pub fn merge_empty_overlay_table_is_created_test() -> Nil {
  let out = merged("a = 1\n", "[empty]\n")
  assert_valid(out)
  let assert Ok(tomlet.StandardTableValue([])) =
    tomlet.get(parse(out), ["empty"])
  Nil
}

pub fn merge_preserves_crlf_test() -> Nil {
  let out = merged("[sun]\r\ntemp = \"hot\"\r\n", "[sun]\nradius = 5\n")
  assert out == "[sun]\r\ntemp = \"hot\"\r\nradius = 5\r\n"
  Nil
}

pub fn merge_quoted_keys_test() -> Nil {
  let out =
    merged("[\"a b\"]\n\"c.d\" = 1\n", "[\"a b\"]\n\"c.d\" = 2\n\"e f\" = 3\n")
  assert_valid(out)
  let doc = parse(out)
  let assert Ok(2) = tomlet.get_int(doc, ["a b", "c.d"])
  let assert Ok(3) = tomlet.get_int(doc, ["a b", "e f"])
  Nil
}

// ---- arrays ----

pub fn merge_replaces_arrays_by_default_test() -> Nil {
  assert merged("ports = [1, 2]\n", "ports = [3]\n") == "ports = [3]\n"
  Nil
}

pub fn merge_appends_arrays_test() -> Nil {
  let assert Ok(out) =
    merged_with("ports = [1, 2]\n", "ports = [3]\n", appending())
  assert out == "ports = [1, 2, 3]\n"
  Nil
}

pub fn merge_appends_multiline_arrays_test() -> Nil {
  let assert Ok(out) =
    merged_with(
      "ports = [\n  1, # one\n  2,\n]\n",
      "ports = [3, 4]\n",
      appending(),
    )
  assert_valid(out)
  assert out == "ports = [\n  1, # one\n  2,\n  3,\n  4,\n]\n"
  Nil
}

pub fn merge_replaces_array_of_tables_by_default_test() -> Nil {
  let out =
    merged(
      "[[server]]\nname = \"a\"\n[[server]]\nname = \"b\"\n\n[other]\nx = 1\n",
      "[[server]]\nname = \"c\"\n",
    )
  assert_valid(out)
  let doc = parse(out)
  let assert Ok(tomlet.ArrayOfTablesValue([record])) =
    tomlet.get(doc, ["server"])
  assert record == [#(["name"], tomlet.StringValue("c"))]
  let assert Ok(1) = tomlet.get_int(doc, ["other", "x"])
  Nil
}

pub fn merge_appends_array_of_tables_test() -> Nil {
  let assert Ok(out) =
    merged_with(
      "[[server]]\nname = \"a\"\n",
      "# third\n[[server]]\nname = \"c\"\n[server.meta]\nzone = 1\n\n[[server]]\nname = \"d\"\n",
      appending(),
    )
  assert_valid(out)
  assert out
    == "[[server]]\nname = \"a\"\n\n# third\n[[server]]\nname = \"c\"\n[server.meta]\nzone = 1\n\n[[server]]\nname = \"d\"\n"
  Nil
}

pub fn merge_array_of_tables_into_missing_key_test() -> Nil {
  let out = merged("a = 1\n", "[[server]]\nname = \"c\"\n")
  assert out == "a = 1\n\n[[server]]\nname = \"c\"\n"
  Nil
}

pub fn merge_array_of_tables_replaces_inline_array_test() -> Nil {
  let assert Ok(out) =
    merged_with(
      "server = [{ name = \"a\" }]\n",
      "[[server]]\nname = \"c\"\n",
      appending(),
    )
  assert_valid(out)
  let assert Ok(tomlet.ArrayOfTablesValue([_])) =
    tomlet.get(parse(out), ["server"])
  Nil
}

pub fn merge_inline_array_replaces_array_of_tables_test() -> Nil {
  let out =
    merged("[[server]]\nname = \"a\"\n", "server = [{ name = \"c\" }]\n")
  assert out == "server = [{ name = \"c\" }]\n"
  Nil
}

// ---- type conflicts ----

pub fn merge_table_replaces_scalar_test() -> Nil {
  let out = merged("sun = \"hot\"\nx = 1\n", "[sun]\ntemp = \"cool\"\n")
  assert_valid(out)
  let doc = parse(out)
  let assert Ok("cool") = tomlet.get_string(doc, ["sun", "temp"])
  let assert Ok(1) = tomlet.get_int(doc, ["x"])
  Nil
}

pub fn merge_dotted_table_replaces_scalar_test() -> Nil {
  let out = merged("sun = \"hot\"\n", "sun.temp = \"cool\"\n")
  assert_valid(out)
  let assert Ok("cool") = tomlet.get_string(parse(out), ["sun", "temp"])
  Nil
}

pub fn merge_scalar_replaces_standard_table_test() -> Nil {
  let out =
    merged(
      "a = 1\n[sun]\ntemp = \"hot\"\n[sun.core]\niron = true\n[moon]\nx = 1\n",
      "sun = \"gone\"\n",
    )
  assert_valid(out)
  let doc = parse(out)
  let assert Ok("gone") = tomlet.get_string(doc, ["sun"])
  let assert Ok(1) = tomlet.get_int(doc, ["moon", "x"])
  Nil
}

pub fn merge_scalar_replaces_inline_table_test() -> Nil {
  assert merged("sun = { temp = \"hot\" }\n", "sun = 1\n") == "sun = 1\n"
  Nil
}

pub fn merge_replaces_implicit_parent_test() -> Nil {
  list.each(
    [
      #("[a.b]\n", "a = 3\n"),
      #("[a.b.c]\n", "a = 3\n"),
      #("[a.b.c]\n", "[a]\nb = 3\n"),
      #("[a.b]\n", "[[a]]\nx = 3\n"),
      #("[a.b.c]\n", "[[a.b]]\nx = 3\n"),
      #("[[a.b]]\nx = 1\n", "a = 3\n"),
    ],
    fn(example) {
      list.each([tomlet.ReplaceArrays, tomlet.AppendArrays], fn(arrays) {
        let options = tomlet.merge_options() |> tomlet.merge_arrays(arrays)
        let assert Ok(output) = merged_with(example.0, example.1, options)
        let assert Ok(actual) = tom.parse(output)
        let assert Ok(expected) = tom.parse(example.1)
        assert actual == expected
      })
    },
  )
}

pub fn merge_rejects_replacing_implicit_parent_test() -> Nil {
  list.each(
    [
      #("[a.b]\n", "a = 3\n", ["a"]),
      #("[a.b.c]\n", "[a]\nb = 3\n", ["a", "b"]),
      #("[a.b]\n", "[[a]]\nx = 3\n", ["a"]),
      #("[[a.b]]\nx = 1\n", "a = 3\n", ["a"]),
    ],
    fn(example) {
      let assert Error(tomlet.MergeTypeConflict(path)) =
        merged_with(example.0, example.1, rejecting())
      assert path == example.2
    },
  )
}

pub fn merge_inline_table_preserves_implicit_children_test() -> Nil {
  list.each([tomlet.merge_options(), rejecting()], fn(options) {
    let assert Ok(output) = merged_with("[a.b.c]\n", "a = { x = 3 }\n", options)
    assert tomlet.to_dynamic(parse(output))
      == tomlet.to_dynamic(parse("[a]\nx = 3\n[a.b.c]\n"))
  })
}

pub fn merge_table_replaces_array_of_tables_test() -> Nil {
  let out = merged("[[sun]]\ntemp = \"hot\"\n", "[sun]\ntemp = \"cool\"\n")
  assert_valid(out)
  let assert Ok("cool") = tomlet.get_string(parse(out), ["sun", "temp"])
  Nil
}

pub fn merge_array_of_tables_replaces_table_test() -> Nil {
  let out = merged("[sun]\ntemp = \"hot\"\n", "[[sun]]\ntemp = \"cool\"\n")
  assert_valid(out)
  let assert Ok(tomlet.ArrayOfTablesValue([_])) =
    tomlet.get(parse(out), ["sun"])
  Nil
}

pub fn merge_table_replaces_scalar_inside_inline_table_test() -> Nil {
  let out = merged("a = { b = 1 }\n", "[a.b]\nc = 2\n")
  assert_valid(out)
  let assert Ok(2) = tomlet.get_int(parse(out), ["a", "b", "c"])
  Nil
}

pub fn merge_reject_table_over_scalar_test() -> Nil {
  let assert Error(tomlet.MergeTypeConflict(["sun"])) =
    merged_with("sun = \"hot\"\n", "[sun]\ntemp = \"cool\"\n", rejecting())
  Nil
}

pub fn merge_reject_scalar_over_table_test() -> Nil {
  let assert Error(tomlet.MergeTypeConflict(["sun"])) =
    merged_with("[sun]\ntemp = \"hot\"\n", "sun = 1\n", rejecting())
  Nil
}

pub fn merge_reject_dotted_path_through_scalar_test() -> Nil {
  let assert Error(tomlet.MergeTypeConflict(["sun"])) =
    merged_with("sun = 1\n", "sun.temp.c = 2\n", rejecting())
  Nil
}

pub fn merge_reject_table_over_array_of_tables_test() -> Nil {
  let assert Error(tomlet.MergeTypeConflict(["sun"])) =
    merged_with("[[sun]]\nx = 1\n", "[sun]\nx = 2\n", rejecting())
  Nil
}

pub fn merge_reject_allows_scalar_and_array_swaps_test() -> Nil {
  let assert Ok("a = [1]\nb = 2\n") =
    merged_with("a = 1\nb = [2]\n", "a = [1]\nb = 2\n", rejecting())
  Nil
}

// ---- merge_all ----

pub fn merge_all_empty_is_new_test() -> Nil {
  let assert Ok(doc) = tomlet.merge_all([])
  assert tomlet.to_string(doc) == ""
  Nil
}

pub fn merge_all_single_returns_document_test() -> Nil {
  let assert Ok(doc) = tomlet.merge_all([parse("a =   1\n")])
  assert tomlet.to_string(doc) == "a =   1\n"
  Nil
}

pub fn merge_all_later_documents_win_test() -> Nil {
  let assert Ok(doc) =
    tomlet.merge_all([
      parse("[sun]\ntemp = \"hot\"\nradius = \"really big\"\n"),
      parse("[sun]\ntemp = \"cool\"\n"),
      parse("sun.temp = \"warm\"\n[moon]\nx = 1\n"),
    ])
  let assert Ok("warm") = tomlet.get_string(doc, ["sun", "temp"])
  let assert Ok("really big") = tomlet.get_string(doc, ["sun", "radius"])
  let assert Ok(1) = tomlet.get_int(doc, ["moon", "x"])
  Nil
}

pub fn merge_all_with_options_test() -> Nil {
  let assert Ok(doc) =
    tomlet.merge_all_with(
      [parse("p = [1]\n"), parse("p = [2]\n"), parse("p = [3]\n")],
      appending(),
    )
  assert tomlet.to_string(doc) == "p = [1, 2, 3]\n"
  let assert Error(tomlet.MergeTypeConflict(["p"])) =
    tomlet.merge_all_with([parse("p = 1\n"), parse("[p]\n")], rejecting())
  Nil
}

pub fn merge_result_decodes_test() -> Nil {
  let assert Ok(doc) =
    tomlet.merge(
      parse("[sun]\ntemp = \"hot\"\nradius = 5\n"),
      parse("[sun]\ntemp = \"cool\"\n"),
    )
  assert_valid(tomlet.to_string(doc))
  let assert Ok(tomlet.StandardTableValue(entries)) = tomlet.get(doc, ["sun"])
  assert list.length(entries) == 2
  Nil
}

// ---- merge_values ----

fn table(entries: List(#(String, tomlet.Value))) -> tomlet.Value {
  tomlet.StandardTableValue(list.map(entries, fn(e) { #([e.0], e.1) }))
}

pub fn merge_values_deep_merges_tables_test() -> Nil {
  let base =
    table([
      #(
        "sun",
        table([
          #("temp", tomlet.StringValue("hot")),
          #("radius", tomlet.StringValue("big")),
        ]),
      ),
    ])
  let over = table([#("sun", table([#("temp", tomlet.StringValue("cool"))]))])
  assert tomlet.merge_values(base, over)
    == table([
      #(
        "sun",
        table([
          #("temp", tomlet.StringValue("cool")),
          #("radius", tomlet.StringValue("big")),
        ]),
      ),
    ])
  Nil
}

pub fn merge_values_normalizes_dotted_entries_test() -> Nil {
  let base =
    tomlet.StandardTableValue([
      #(["sun", "temp"], tomlet.StringValue("hot")),
      #(["sun", "radius"], tomlet.IntValue(5)),
    ])
  let over =
    tomlet.InlineTableValue([
      #(["sun"], tomlet.InlineTableValue([#(["temp"], tomlet.IntValue(1))])),
      #(["moon"], tomlet.BoolValue(True)),
    ])
  assert tomlet.merge_values(base, over)
    == tomlet.StandardTableValue([
      #(
        ["sun"],
        tomlet.StandardTableValue([
          #(["temp"], tomlet.IntValue(1)),
          #(["radius"], tomlet.IntValue(5)),
        ]),
      ),
      #(["moon"], tomlet.BoolValue(True)),
    ])
  Nil
}

pub fn merge_values_non_tables_overlay_wins_test() -> Nil {
  assert tomlet.merge_values(tomlet.IntValue(1), tomlet.StringValue("x"))
    == tomlet.StringValue("x")
  assert tomlet.merge_values(table([]), tomlet.IntValue(1))
    == tomlet.IntValue(1)
  assert tomlet.merge_values(
      tomlet.ArrayValue([tomlet.IntValue(1)]),
      tomlet.ArrayValue([tomlet.IntValue(2)]),
    )
    == tomlet.ArrayValue([tomlet.IntValue(2)])
  Nil
}

pub fn merge_values_with_append_test() -> Nil {
  let assert Ok(tomlet.ArrayValue([tomlet.IntValue(1), tomlet.IntValue(2)])) =
    tomlet.merge_values_with(
      tomlet.ArrayValue([tomlet.IntValue(1)]),
      tomlet.ArrayValue([tomlet.IntValue(2)]),
      appending(),
    )
  let assert Ok(tomlet.ArrayOfTablesValue([[], [#(["a"], tomlet.IntValue(1))]])) =
    tomlet.merge_values_with(
      tomlet.ArrayOfTablesValue([[]]),
      tomlet.ArrayOfTablesValue([[#(["a"], tomlet.IntValue(1))]]),
      appending(),
    )
  Nil
}

pub fn merge_values_with_reject_test() -> Nil {
  let assert Error(tomlet.MergeTypeConflict(["sun", "core"])) =
    tomlet.merge_values_with(
      table([#("sun", table([#("core", tomlet.IntValue(1))]))]),
      table([#("sun", table([#("core", table([]))]))]),
      rejecting(),
    )
  Nil
}

pub fn merge_array_of_tables_into_inline_table_fails_test() -> Nil {
  let assert Error(tomlet.MergeEditFailed(["a", "s"], tomlet.KeyConflict(_))) =
    tomlet.merge(parse("a = { s = [1] }\n"), parse("[[a.s]]\nn = 1\n"))
  Nil
}

pub fn merge_array_table_child_after_unrelated_section_test() -> Nil {
  let over =
    "[[servers]]\nname = \"one\"\n[logging]\nlevel = \"info\"\n# TLS settings\n[servers.tls]\nenabled = true\n"
  list.each([tomlet.merge_options(), rejecting(), appending()], fn(options) {
    let assert Ok(out) = merged_with("", over, options)
    let doc = parse(out)
    let assert Ok(tomlet.ArrayOfTablesValue([record])) =
      tomlet.get(doc, ["servers"])
    assert record
      == [
        #(["name"], tomlet.StringValue("one")),
        #(["tls", "enabled"], tomlet.BoolValue(True)),
      ]
    let assert Ok("info") = tomlet.get_string(doc, ["logging", "level"])
    let assert Ok(True) = tomlet.get_bool(doc, ["servers", "tls", "enabled"])
    assert out
      == "[[servers]]\nname = \"one\"\n\n[logging]\nlevel = \"info\"\n\n# TLS settings\n[servers.tls]\nenabled = true\n"
  })
}

pub fn merge_nested_array_after_unrelated_section_test() -> Nil {
  let over =
    "[[servers]]\nname = \"one\"\n[logging]\nlevel = \"info\"\n[[servers.routes]]\npath = \"/\"\n[metrics]\nenabled = true\n[[servers.routes]]\npath = \"/health\"\n"
  let assert Ok(out) =
    merged_with("[[servers]]\nname = \"base\"\n", over, appending())
  let doc = parse(out)
  let assert Ok(tomlet.ArrayOfTablesValue([base, added])) =
    tomlet.get(doc, ["servers"])
  assert base == [#(["name"], tomlet.StringValue("base"))]
  let assert Ok(tomlet.ArrayOfTablesValue([first, second])) =
    tomlet.get(doc, ["servers", "routes"])
  assert added
    == [
      #(["name"], tomlet.StringValue("one")),
      #(["routes"], tomlet.ArrayOfTablesValue([first, second])),
    ]
  assert first == [#(["path"], tomlet.StringValue("/"))]
  assert second == [#(["path"], tomlet.StringValue("/health"))]
  Nil
}

pub fn merge_replaces_dotted_subtree_inside_inline_table_test() -> Nil {
  let out = merged("a = { b.c = 1, keep = 9 }\n", "a = { b = 2 }\n")
  let doc = parse(out)
  let assert Ok(2) = tomlet.get_int(doc, ["a", "b"])
  let assert Ok(9) = tomlet.get_int(doc, ["a", "keep"])
  let assert Error(tomlet.KeyNotFound(_)) = tomlet.get(doc, ["a", "b", "c"])
  Nil
}

pub fn merge_replaces_deep_dotted_subtree_inside_inline_table_test() -> Nil {
  let out =
    merged(
      "a = { nested = { b.c.d = 1, b.keep = 9 }, other = 10 }\n",
      "[a.nested.b]\nc = 2\n",
    )
  let doc = parse(out)
  let assert Ok(2) = tomlet.get_int(doc, ["a", "nested", "b", "c"])
  let assert Ok(9) = tomlet.get_int(doc, ["a", "nested", "b", "keep"])
  let assert Ok(10) = tomlet.get_int(doc, ["a", "other"])
  Nil
}

pub fn merge_replaces_dotted_subtree_keeps_inline_comments_test() -> Nil {
  let out =
    merged(
      "a = {\n  b.c = 1,\n  keep = 9, # keep this\n  b.d = 2,\n  # closing\n}\n",
      "a = { b = 3 }\n",
    )
  let doc = parse(out)
  let assert Ok(3) = tomlet.get_int(doc, ["a", "b"])
  let assert Ok(9) = tomlet.get_int(doc, ["a", "keep"])
  assert string.contains(out, "# keep this")
  assert string.contains(out, "# closing")
  Nil
}

pub fn merge_values_dotted_inline_tables_remain_writable_test() -> Nil {
  let assert Ok(base) = tomlet.parse_value("{a.b = 1, a.deep.x = 3}")
  let assert Ok(over) = tomlet.parse_value("{a.c = 2, fresh.deep.child = 4}")
  let assert tomlet.InlineTableValue(entries) = tomlet.merge_values(base, over)
  let assert Ok(doc) = tomlet.set_inline_table(tomlet.new(), ["value"], entries)
  let doc = parse(tomlet.to_string(doc))
  let assert Ok(1) = tomlet.get_int(doc, ["value", "a", "b"])
  let assert Ok(2) = tomlet.get_int(doc, ["value", "a", "c"])
  let assert Ok(3) = tomlet.get_int(doc, ["value", "a", "deep", "x"])
  let assert Ok(4) = tomlet.get_int(doc, ["value", "fresh", "deep", "child"])
  Nil
}

pub fn merge_replacement_keeps_next_header_comments_test() -> Nil {
  list.each(["[[a]]\nx = 1\n", "[a]\nx = 1\n"], fn(section) {
    let out =
      merged(section <> "\n# about b\n# more about b\n[b]\ny = 2\n", "a = 3\n")
    assert out == "a = 3\n\n# about b\n# more about b\n[b]\ny = 2\n"
    assert_valid(out)
  })
}

pub fn merge_keeps_children_with_each_array_record_test() -> Nil {
  let base =
    "[[servers]]\nid = 0\n[servers.meta]\nrank = 0\n[[servers.routes]]\npath = '/base'\n"
  let over =
    "[[servers]]\nid = 1\n[logging]\nenabled = true\n[servers.meta]\nrank = 10\n[[servers.routes]]\npath = '/one'\n[[servers]]\nid = 2\n[metrics]\nenabled = true\n[servers.meta]\nrank = 20\n[[servers.routes]]\npath = '/two'\n"
  list.each([tomlet.ReplaceArrays, tomlet.AppendArrays], fn(arrays) {
    list.each([tomlet.OverlayWins, tomlet.RejectConflict], fn(conflicts) {
      let options =
        tomlet.merge_options()
        |> tomlet.merge_arrays(arrays)
        |> tomlet.merge_type_conflicts(conflicts)
      let assert Ok(out) = merged_with(base, over, options)
      assert_valid(out)
      let assert Ok(doc) = tom.parse(out)
      let assert Ok(tom.ArrayOfTables(records)) = tom.get(doc, ["servers"])
      let actual =
        list.map(records, fn(record) {
          let assert Ok(id) = tom.get_int(record, ["id"])
          let assert Ok(rank) = tom.get_int(record, ["meta", "rank"])
          let assert Ok(tom.ArrayOfTables([route])) =
            tom.get(record, ["routes"])
          let assert Ok(path) = tom.get_string(route, ["path"])
          #(id, rank, path)
        })
      let expected = case arrays {
        tomlet.ReplaceArrays -> [#(1, 10, "/one"), #(2, 20, "/two")]
        tomlet.AppendArrays -> [
          #(0, 0, "/base"),
          #(1, 10, "/one"),
          #(2, 20, "/two"),
        ]
      }
      assert actual == expected
    })
  })
}

pub fn merge_prunes_dotted_entries_at_each_inline_position_test() -> Nil {
  list.each(
    [
      "b.first = [1, { z = \"# = , }\" }], keep = 9",
      "keep = 9, b.first = 'literal#{}', after = 10",
      "keep = 9, b.first = true",
      "b.first = 1, keep = 9, b.second = 2",
      "b.first = 1, b.second = 2",
      "\"b.c\" = 8, b.first = 1, keep = 9",
    ],
    fn(body) {
      let source = "a = { " <> body <> " }\r\n"
      let before = parse(source)
      let out = merged(source, "a = { b = 3 }\n")
      let doc = parse(out)
      let assert Ok(3) = tomlet.get_int(doc, ["a", "b"])
      list.each(["keep", "after", "b.c"], fn(key) {
        assert tomlet.get(doc, ["a", key]) == tomlet.get(before, ["a", key])
      })
      assert !string.contains(string.replace(out, "\r\n", ""), "\n")
    },
  )
}

pub fn merge_pruning_keeps_escaped_keys_comments_and_crlf_test() -> Nil {
  let out =
    merged(
      "a = {\r\n  b.first = [1, { z = '# = , }' }],\r\n  \"quote\\\"\\\\\" = '# keep {}', # sibling\r\n  b.second = 2,\r\n  # closing\r\n}\r\n",
      "a = { b = 3 }\n",
    )
  let doc = parse(out)
  let assert Ok(3) = tomlet.get_int(doc, ["a", "b"])
  let assert Ok("# keep {}") = tomlet.get_string(doc, ["a", "quote\"\\"])
  assert string.contains(out, "'# keep {}'")
  assert string.contains(out, "# sibling")
  assert string.contains(out, "# closing")
  assert !string.contains(string.replace(out, "\r\n", ""), "\n")
  Nil
}

pub fn merge_all_pruned_inline_path_remains_editable_test() -> Nil {
  let assert Ok(doc) =
    tomlet.merge_all([
      parse("a = { b.c = 1, keep = 9 } # base\r\n"),
      parse("a = { b = 2 }\n"),
      parse("[a.b]\nd = 3\n"),
    ])
  let assert Ok(doc) = tomlet.set_int(doc, ["a", "b", "later"], 4)
  let out = tomlet.to_string(doc)
  let doc = parse(out)
  let assert Ok(9) = tomlet.get_int(doc, ["a", "keep"])
  let assert Ok(3) = tomlet.get_int(doc, ["a", "b", "d"])
  let assert Ok(4) = tomlet.get_int(doc, ["a", "b", "later"])
  let assert Error(tomlet.KeyNotFound(_)) = tomlet.get(doc, ["a", "b", "c"])
  assert string.contains(out, "# base\r\n")
  assert !string.contains(string.replace(out, "\r\n", ""), "\n")
  Nil
}

pub fn merge_mixed_array_styles_replace_with_all_options_test() -> Nil {
  list.each([tomlet.ReplaceArrays, tomlet.AppendArrays], fn(arrays) {
    list.each([tomlet.OverlayWins, tomlet.RejectConflict], fn(conflicts) {
      let options =
        tomlet.merge_options()
        |> tomlet.merge_arrays(arrays)
        |> tomlet.merge_type_conflicts(conflicts)
      let assert Ok(out) =
        merged_with(
          "servers = [{ id = 0 }]\n",
          "[[servers]]\nid = 1\n",
          options,
        )
      let assert Ok(tomlet.ArrayOfTablesValue([[#(["id"], tomlet.IntValue(1))]])) =
        tomlet.get(parse(out), ["servers"])
      let assert Ok(out) =
        merged_with(
          "[[servers]]\nid = 0\n",
          "servers = [{ id = 1 }]\n",
          options,
        )
      let assert Ok(tomlet.ArrayValue([
        tomlet.InlineTableValue([#(["id"], tomlet.IntValue(1))]),
      ])) = tomlet.get(parse(out), ["servers"])
    })
  })
}

pub fn merge_values_from_get_keeps_nested_array_records_test() -> Nil {
  let doc =
    parse(
      "[[outer.workers]]\nid = 1\n[other]\nx = 0\n[outer.workers.meta]\nrank = 4\n[[outer.workers.jobs]]\nid = 9\n[[outer.workers]]\nid = 2\n[outer.workers.empty]\n[[outer.workers]]\n",
    )
  let assert Ok(outer) = tomlet.get(doc, ["outer"])
  let merged =
    tomlet.merge_values(outer, table([#("enabled", tomlet.BoolValue(True))]))
  let assert Ok(tomlet.ArrayOfTablesValue([_, _, []])) =
    tomlet.value_get(merged, ["workers"])
  assert tomlet.value_get(merged, ["workers", "1", "empty"]) == Ok(table([]))
  list.each(
    [
      #(["0", "id"], 1),
      #(["0", "meta", "rank"], 4),
      #(["0", "jobs", "0", "id"], 9),
      #(["1", "id"], 2),
    ],
    fn(example) {
      assert tomlet.value_get(merged, ["workers", ..example.0])
        == Ok(tomlet.IntValue(example.1))
    },
  )
}

pub fn merge_values_standard_children_into_inline_are_writable_test() -> Nil {
  let child = table([#("deep", table([#("id", tomlet.IntValue(7))]))])
  let records =
    tomlet.ArrayOfTablesValue([[#(["name"], tomlet.StringValue("one"))]])
  let over =
    table([#("child", child), #("extra", child), #("records", records)])
  let assert Ok(base) = tomlet.parse_value("{ child = 0 }")
  let assert tomlet.InlineTableValue(entries) = tomlet.merge_values(base, over)
  let assert Ok(doc) =
    tomlet.set_inline_table(tomlet.new(), ["result"], entries)
  let reparsed = parse(tomlet.to_string(doc))
  assert tomlet.get_int(reparsed, ["result", "child", "deep", "id"]) == Ok(7)
  assert tomlet.get_int(reparsed, ["result", "extra", "deep", "id"]) == Ok(7)
  assert tomlet.get(reparsed, ["result", "records", "0", "name"])
    == Ok(tomlet.StringValue("one"))
}

pub fn merge_retains_header_and_inline_destination_comments_test() -> Nil {
  let base = "server = {} # base\n[keep]  # production\n"
  let over =
    "[server]\n# milliseconds\ntimeout = 500 # override\n# extra\n[server.tls] # optional\n[new] # from overlay\n[[new.jobs]] # record\n"
  let output = merged(base, over)
  assert output
    == "# milliseconds\n# override\n# extra\n# optional\nserver = { timeout = 500, tls = {} } # base\n[keep]  # production\n\n[new] # from overlay\n\n[[new.jobs]] # record\n"
  let assert Ok(_) = tomlet.parse_with(output, tomlet.Toml10)
  Nil
}

pub fn merge_accepts_escaped_line_breaks_in_parsed_keys_test() -> Nil {
  let base = parse("\"old\\nkey\" = 1\ninline = {}\n")
  let over =
    parse(
      "\"old\\u000Akey\" = 2\n\"new\\u000Dkey\".\"nested\\u000Akey\" = 3\n[inline]\n\"item\\u000Akey\" = 4\n",
    )
  let assert Ok(doc) = tomlet.merge(base, over)
  let output = tomlet.to_string(doc)
  assert string.contains(output, "\"old\\nkey\" = 2")
  assert string.contains(
    output,
    "[\"new\\u000Dkey\"]\n\"nested\\u000Akey\" = 3",
  )
  assert string.contains(output, "\"item\\u000Akey\" = 4")
  let reparsed = parse(output)
  assert tomlet.get_int(reparsed, ["old\nkey"]) == Ok(2)
  assert tomlet.get_int(reparsed, ["new\rkey", "nested\nkey"]) == Ok(3)
  let assert Error(tomlet.InvalidKeySegment(_)) =
    tomlet.set_int(base, ["old\nkey"], 4)
  Nil
}
