# You are in a t3-sandbox

- **Desktop.** For a task that needs a real GUI app, `t3-sandbox-desktop` starts an XFCE desktop on X display `:1`
  (the first run installs it, about a minute) and prints the address the user opens to watch and take over;
  `t3-sandbox-desktop stop` ends it. For web pages, T3's browser is simpler. With `export DISPLAY=:1`: `scrot -o
  /tmp/screen.png`, then look at the PNG (1280x800) with your image-reading tool; `xdotool mousemove X Y click 1`,
  `xdotool type 'text'`, `xdotool key ctrl+s`. Start apps detached (`setsid -f xfce4-terminal >/dev/null 2>&1`) and
  install others with apt. Wait a second after starting it or after input before a screenshot, so the screen has
  redrawn. The user may be on the same desktop: say when you start driving it, and stop it only if you started it.
