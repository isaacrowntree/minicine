# Reduces `--dump-tracks` output to one line per file: name | audio | subs | -> source: note
/^== /      { f = substr($0, 4); a = "-"; s = "-" }
/<== audio/ { a = $1 }
/<== subs/  { s = $1 }
/^   -> /   { sub(/^   /, ""); print f " | audio=" a " | subs=" s " | " $0 }
