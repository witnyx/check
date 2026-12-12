# Compares the "not affected" entries of two versions of the Witnyx configuration: the base commit's (the first file,
# empty when the base has none) and the pull request's (the second). Prints the Markdown section that lists the
# entries the pull request adds or changes, or nothing when it adds or changes none. -v config=NAME names the file in
# the text. Run it with LC_ALL=C: it reads bytes.
#
# A reviewer trusts this list, so it reads only the YAML that witnyx init, propose_not_affected and vex import write,
# and nothing that YAML could read another way. The document's keys start their lines, as plain keys. notAffected:
# holds one "- " item per entry, and every line of an entry is one plain key, at one indentation, with a value that
# is plain, quoted on that line, or a | or > block. Anything else exits with 2, and then a person reviews the whole
# change: a quoted key, an alias, an anchor, a tag, flow style, a value over several lines, a key twice, a document
# that does not start its keys at the start of a line, a control character, or a byte YAML 1.1 reads as a line break
# (CR, NEL, LS or PS) inside a line. An entry is changed when one of its keys or values changed, comments aside; its
# id and component name it.
#
# Text from the files goes in code spans, cleaned as md_code in lib.sh and issue.jq clean it.

BEGIN {
  max = 30
  BAD = "\001"
}

function clean(v) {
  gsub(/[\001-\037\177`|<>]/, "", v)
  sub(/^ +/, "", v)
  sub(/ +$/, "", v)
  return v
}

# code(V): V in a code span, cut at 200 bytes, and at a whole UTF-8 character, so that 30 rows stay far below a
# comment's limit.
function code(v) {
  v = clean(v)
  if (length(v) > 200) {
    v = substr(v, 1, 199)
    sub(/[\300-\377][\200-\277]*$/, "", v)
    v = v "…"
  }
  return v == "" ? "" : "`" v "`"
}

# scalar(V): the value after "key:" as YAML reads it, or BAD when YAML could read it as more than one line of text:
# "" for none or null, a quoted value without its quotes, a plain one without a trailing comment, the header of a
# block. Sets block when V starts a | or > block.
function scalar(v,   q, rest) {
  block = 0
  sub(/^[ \t]+/, "", v)
  if (v == "" || v ~ /^#/) return ""
  q = substr(v, 1, 1)
  if (q == "\"" || q == "'") {
    # Closed on this line, with nothing after it but a comment. The text stays as written, escapes and all: a change
    # to it is a change, and the table shows what a person can check.
    if (!(q == "\"" ? match(v, /^"([^"\\]|\\.)*"/) : match(v, /^'([^']|'')*'/))) return BAD
    rest = substr(v, RLENGTH + 1)
    if (rest !~ /^([ \t]+(#.*)?)?$/) return BAD
    return substr(v, 2, RLENGTH - 2)
  }
  if (match(v, /[ \t]#/)) v = substr(v, 1, RSTART - 1)
  sub(/[ \t]+$/, "", v)
  if (v ~ /^[|>]/) {
    if (v !~ /^[|>][-+0-9]*$/) return BAD
    block = 1
    return v
  }
  if (v ~ /^[][,{}&*!%@`]/ || v ~ /^[-?:]([ \t]|$)/ || v ~ /:([ \t]|$)/) return BAD
  if (v == "~" || v == "null" || v == "Null" || v == "NULL") return ""
  return v
}

# field(BODY, COLUMN): one line of the current entry, from its key on; COLUMN is where the key starts.
function field(body, column,   key, v) {
  if (!match(body, /^[A-Za-z_][A-Za-z0-9_]*[ \t]*:([ \t]|$)/)) {
    bad = 1
    return
  }
  key = substr(body, 1, RLENGTH)
  sub(/[ \t]*:[ \t]*$/, "", key)
  v = scalar(substr(body, RLENGTH + 1))
  if (v == BAD || (side, k, key) in has) {
    bad = 1
    return
  }
  has[side, k, key] = 1
  if (block) inside = column
  fp[side, k] = fp[side, k] SUBSEP key "=" v
  if (key == "id") id[side, k] = v
  else if (key == "component") comp[side, k] = v
  else if (key == "approvedBy") by[side, k] = v
  else if (key == "approvedOn") on[side, k] = v
}

FNR == 1 {
  side = FILENAME == ARGV[1] ? "base" : "head"
  started = 0
  inblock = 0
  indent = -1
  column = -1
  k = 0
  inside = -1
}

{
  line = $0
  sub(/\r$/, "", line)
  if (line ~ /[\001-\010\013-\037\177]/ || line ~ /\302\205|\342\200[\250\251]/) {
    bad = 1
    next
  }
  if (line ~ /^[ \t]*(#.*)?$/) next
  if (line ~ /^ *\t/ || line ~ /^\.\.\.([ \t]|$)/) {
    bad = 1
    next
  }
  if (line ~ /^---([ \t]|$)/) {
    if (started || line !~ /^---[ \t]*(#.*)?$/) bad = 1
    next
  }
  match(line, /^ */)
  depth = RLENGTH
  if (depth == 0 && line !~ /^-/) {
    # A key of the document; it ends the list before it.
    started = 1
    inblock = 0
    if (!match(line, /^[A-Za-z_][A-Za-z0-9_]*[ \t]*:([ \t]|$)/)) {
      bad = 1
      next
    }
    key = substr(line, 1, RLENGTH)
    sub(/[ \t]*:[ \t]*$/, "", key)
    if ((side, key) in top) bad = 1
    top[side, key] = 1
    if (key == "notAffected") {
      rest = substr(line, RLENGTH + 1)
      if (rest ~ /^[ \t]*\[\][ \t]*(#.*)?$/) next
      v = scalar(rest)
      if (v == "" && !block) inblock = 1
      else bad = 1
    }
    next
  }
  if (!started) {
    bad = 1
    next
  }
  if (!inblock) next
  if (inside >= 0 && depth > inside) {
    fp[side, k] = fp[side, k] SUBSEP substr(line, depth + 1)
    next
  }
  inside = -1
  if (substr(line, depth + 1) ~ /^-/) {
    if (indent < 0) indent = depth
    if (depth != indent || !match(substr(line, depth + 1), /^- +/)) {
      bad = 1
      next
    }
    k = ++n[side]
    column = depth + RLENGTH
    field(substr(line, column + 1), column)
    next
  }
  if (k == 0 || depth != column) {
    # Not a list of entries under notAffected:, or a line that is not one key of the entry.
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
