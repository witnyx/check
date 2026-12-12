# Compares the "not affected" entries of two versions of the Witnyx configuration: the base branch's (the first file,
# empty when the pull request adds the file) and the pull request's (the second). Prints the Markdown section that
# lists the entries the pull request adds or changes, or nothing when it adds or changes none. -v config=NAME names
# the file in the text.
#
# It reads YAML's block style, as witnyx init, propose_not_affected and vex import write it: notAffected: at the start
# of a line, then one "- " item per entry, with one "key: value" on each line. An entry is changed when one of its
# keys or values changed, comments aside; its id and component name it. When a file writes notAffected in a way it
# cannot read, such as [{...}], it prints nothing and exits with 2: then a person reviews the whole change.
#
# Text from the files goes in code spans, cleaned as md_code in lib.sh and issue.jq clean it.

BEGIN { max = 30 }

function clean(v) {
  gsub(/[[:cntrl:]`|<>]/, "", v)
  sub(/^ +/, "", v)
  sub(/ +$/, "", v)
  return v
}

# code(V): V in a code span, cut at 200 characters so that 30 rows stay far below a comment's limit.
function code(v) {
  v = clean(v)
  if (length(v) > 200) v = substr(v, 1, 199) "…"
  return v == "" ? "" : "`" v "`"
}

# value(V): a scalar as YAML reads it, near enough: without its quotes or a trailing comment; "" for null.
function value(v,   q, i) {
  sub(/^[ \t]+/, "", v)
  q = substr(v, 1, 1)
  if (q == "\"" || q == "'") {
    i = index(substr(v, 2), q)
    return i > 0 ? substr(v, 2, i - 1) : substr(v, 2)
  }
  if (v ~ /^#/) return ""
  if (match(v, /[ \t]#/)) v = substr(v, 1, RSTART - 1)
  sub(/[ \t]+$/, "", v)
  if (v == "~" || v == "null" || v == "Null" || v == "NULL") return ""
  return v
}

# field(BODY, COLUMN): one line of the current entry, without its indentation and its "- "; COLUMN is where BODY
# starts. A key whose value is | or > starts a block scalar: the lines indented below it are its text.
function field(body, column,   key) {
  if (body == "" || body ~ /^#/) return
  if (match(body, /^[A-Za-z_][A-Za-z0-9_]*[ \t]*:([ \t]|$)/)) {
    key = substr(body, 1, RLENGTH)
    sub(/[ \t]*:[ \t]*$/, "", key)
    body = value(substr(body, RLENGTH + 1))
    if (body ~ /^[|>][-+0-9]*$/) scalar = column
    fp[side, k] = fp[side, k] SUBSEP key "=" body
    if (key == "id") id[side, k] = body
    else if (key == "component") comp[side, k] = body
    else if (key == "approvedBy") by[side, k] = body
    else if (key == "approvedOn") on[side, k] = body
  } else {
    fp[side, k] = fp[side, k] SUBSEP value(body)
  }
}

FNR == 1 {
  side = FILENAME == ARGV[1] ? "base" : "head"
  inblock = 0
  indent = -1
  k = 0
  scalar = -1
}

{
  line = $0
  sub(/\r$/, "", line)
  if (line ~ /^[ \t]*(#.*)?$/) next
  if (line ~ /^(---|\.\.\.)([ \t]|$)/) {
    inblock = 0
    next
  }
  if (line ~ /^[^ \t-]/) {
    # A key at the start of a line ends the list before it.
    inblock = 0
    if (line ~ /^notAffected[ \t]*:/) {
      if (seen[side]++) bad = 1
      sub(/^notAffected[ \t]*:/, "", line)
      line = value(line)
      if (line == "") inblock = 1
      else if (line != "[]") bad = 1
    }
    next
  }
  if (!inblock) next
  match(line, /^[ \t]*/)
  depth = RLENGTH
  if (scalar >= 0 && depth > scalar) {
    fp[side, k] = fp[side, k] SUBSEP substr(line, depth + 1)
    next
  }
  scalar = -1
  if (substr(line, depth + 1) ~ /^-([ \t]|$)/ && (indent < 0 || depth == indent)) {
    indent = depth
    k = ++n[side]
    field(substr(line, depth + 3), depth + 2)
    next
  }
  if (k == 0) {
    # Something other than a list under notAffected:.
    bad = 1
    next
  }
  field(substr(line, depth + 1), depth)
}

END {
  if (bad) exit 2
  for (j = 1; j <= n["base"] + 0; j++) {
    before[fp["base", j]] = 1
    key = tolower(id["base", j]) SUBSEP comp["base", j]
    if (!(key in first)) first[key] = j
  }
  count = 0
  for (j = 1; j <= n["head"] + 0; j++) {
    if (fp["head", j] in before) continue
    key = tolower(id["head", j]) SUBSEP comp["head", j]
    change = key in first ? "changed" : "added"
    b = by["head", j]
    o = on["head", j]
    if (b == "") {
      approval = "none yet"
    } else {
      approval = code(b) (o == "" ? "" : ", " code(o))
      if (change == "changed" && by["base", first[key]] == b && on["base", first[key]] == o) {
        approval = approval " (given before this change)"
      } else {
        approval = approval " (in this pull request)"
      }
    }
    count++
    if (count <= max) row[count] = "| " code(id["head", j]) " | " code(comp["head", j]) " | " change " | " approval " |"
  }
  if (count == 0) exit 0
  print "### \"Not affected\" entries changed in this pull request"
  print ""
  print "This pull request adds or changes " count " \"not affected\" " (count == 1 ? "entry" : "entries") " in " \
    code(config) ". An entry counts only once a person has approved it, and that approval is only as trustworthy " \
    "as the review of this change: check that each approval comes from the person it names, and that it covers the " \
    "entry as it reads now."
  print ""
  print "| ID | Component | Change | Approved by |"
  print "|---|---|---|---|"
  for (j = 1; j <= count && j <= max; j++) print row[j]
  if (count > max) {
    print ""
    print "… and " (count - max) " more; the file has them all."
  }
}
