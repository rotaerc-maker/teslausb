#!/bin/bash

declare -a urlargs
IFS='&' read -r -a urlargs <<<"$QUERY_STRING"

declare -i len=${#urlargs[@]}
for ((i=0; i<${len}; i++ ))
do
  val="${urlargs[i]//+/ }"
  urlargs[i]="$(echo -e "${val//%/\\x}")"
done

cd "$DOCUMENT_ROOT/${urlargs[0]}"

destpath="${urlargs[1]}"
destdir=${destpath%/*}
if [ "$destdir" = "$destpath" ]
then
  destdir=.
fi

if [ "$REQUEST_METHOD" = "POST" ]
then
  if [ "$CONTENT_LENGTH" -gt 0 ]
  then
    # Write to a .part file and rename it only when the whole body arrived,
    # so a dropped upload never leaves a truncated file under the real name.
    if mkdir -p "$destdir" && cat > "$destpath.part" &&
       [ "$(stat -c %s "$destpath.part")" = "$CONTENT_LENGTH" ] &&
       mv -f "$destpath.part" "$destpath"
    then
			cat <<- EOF
			HTTP/1.0 200 OK
			Content-type: text/plain

			EOF
      exit 0
    fi
    rm -f "$destpath.part"
  fi
fi

cat << EOF
HTTP/1.0 413 OK
Status: 413 Payload Too Large
Content-type: text/plain

EOF
