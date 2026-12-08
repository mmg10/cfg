#!/usr/bin/env zsh

names=(
  "opencode"
  "command-code"
  "kiro"
)
cmds=(
  "curl -fsSL https://opencode.ai/v2/install | bash"
  "npm i -g command-code@latest"
  "curl -fsSL https://cli.kiro.dev/install | bash"
)

echo "Which tools do you want to install?"
for i in {1..${#names}}; do
  echo "  $i) ${names[i]}"
done
echo "  a) all"
read "?Enter numbers separated by commas (e.g. 1,2): " answer

answer=${answer// /}
if [[ $answer == a || $answer == all ]]; then
  selected=({1..${#names}})
else
  selected=(${(s:,:)answer})
fi

if (( ${#selected} == 0 )); then
  echo "Nothing selected." >&2
  exit 1
fi

# validate all input before installing anything
for n in $selected; do
  if [[ ! $n == <-> ]] || (( n < 1 || n > ${#names} )); then
    echo "Invalid choice: $n" >&2
    exit 1
  fi
done

# dedupe, keep order
selected=(${(u)selected})

for n in $selected; do
  echo "==> Installing ${names[n]}"
  eval "${cmds[n]}" || echo "Failed to install ${names[n]}" >&2
done
