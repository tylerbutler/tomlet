import gleam/list
import gleeunit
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
