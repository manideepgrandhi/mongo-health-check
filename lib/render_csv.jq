# CSV report: one row per check. Every cell is written as ="value" so Excel keeps it as text
# (7/7 and 1-2 do not turn into dates, leading zeros stay). Rows are joined with \n; the script adds \r\n.
def xl: "=\"" + (tostring | gsub("[\r\n]+"; " ") | gsub("\""; "\"\"")) + "\"";
def value($cols; $cells):
  if ($cols | length) == 2 then ($cells[1] | tostring)
  else [range(1; $cols|length) as $i | "\($cols[$i]): \($cells[$i])"] | join("; ") end;

([["server","section","check","value","status","note"]]
 + [.servers[] as $s | $s.sections[] as $sec
    | if $sec.skipped != null then [$s.name, $sec.title, "-", "-", "N/A", "not checked: \($sec.skipped)"]
      else ($sec.tables[] as $t | $t.rows[] | [$s.name, $sec.title, (.cells[0] | tostring), value($t.cols; .cells), .status, .note]) end])
| map(map(xl) | @csv) | join("\n") + "\n"
