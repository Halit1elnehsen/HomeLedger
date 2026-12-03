(function (root) {
  function apply(theme) {
    const selected = theme === "dark" ? "dark" : "light";
    document.documentElement.dataset.theme = selected;
    const meta = document.querySelector('meta[name="theme-color"]');
    if (meta) meta.content = selected === "dark" ? "#211b17" : "#fcf4e8";
    try {
      root.SoftHomeNative?.setTheme(selected);
    } catch {}
  }
  root.SoftHomeAppearance = { apply };
  let theme = "light";
  try {
    theme = localStorage.getItem("softhome_theme") || theme;
  } catch {}
  apply(theme);
})(window);
