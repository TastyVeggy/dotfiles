open() {
    zathura $1 & disown
}

rn_lss() {
  local latest=$(ls -t ~/Pictures/Screenshots/*.png 2>/dev/null | head -n 1)
  
  if [[ -n "$latest" ]]; then
    mv "$latest" "$HOME/Pictures/Screenshots/$1.png"
    echo "Renamed latest screenshot to: $1.png"
  else
    echo "No screenshots found."
  fi
}

fix_tmux() {
  local resurrect_dir="$HOME/.config/tmux/resurrect"
  local corrupt_save=$(ls -t "${resurrect_dir}"/tmux_resurrect_* 2>/dev/null | head -n 1)
  if [ -z "$corrupt_save" ]; then
    echo "No tmux-resurrect saves found"
    return 1
  fi
  rm $corrupt_save

  local second_latest=$(ls -t "${resurrect_dir}"/tmux_resurrect_* 2>/dev/null | head -n 1)

  if [ -n "$second_latest" ]; then
    ln -sf "$second_latest" "${resurrect_dir}/last"
    echo "Everything fixed"
  else
    echo "Removed corrupt save, but no previous backups remain."
  fi
}
