import { describe, expect, it } from "vitest";

import {
  chosenTheme,
  DEFAULT_DARK_THEME,
  DEFAULT_LIGHT_THEME,
  hex,
  importTheme,
  NO_COLORS_HELP,
  PRESET_THEMES,
  THEME_FILE_HELP,
  themeVariables,
} from "./syntax-theme";

describe("presets", () => {
  it("have unique ids, include the defaults, and use #rrggbb colours", () => {
    const ids = PRESET_THEMES.map((theme) => theme.id);
    expect(new Set(ids).size).toBe(ids.length);
    expect(ids).toContain(DEFAULT_LIGHT_THEME);
    expect(ids).toContain(DEFAULT_DARK_THEME);
    for (const theme of PRESET_THEMES) {
      for (const color of Object.values(theme.colors)) expect(hex(color)).toBe(color);
    }
  });

  it("fall back to the mode's default when the chosen theme is gone", () => {
    expect(chosenTheme("imported-gone", true, []).id).toBe(DEFAULT_DARK_THEME);
    expect(chosenTheme("dracula", false, []).id).toBe("dracula");
  });

  it("give kinds a theme leaves out the text colour", () => {
    const nord = chosenTheme("nord", true, []);
    expect(themeVariables(nord, "dark")).toMatchObject({
      "--syn-dark-comment": "#616e88",
      "--syn-dark-variable": "currentColor",
    });
  });
});

describe("importTheme", () => {
  it("reads a VS Code theme with comments and trailing commas", () => {
    const json = `{
      // A comment
      "name": "Night", "type": "dark",
      "colors": { "editor.foreground": "#CCCCCC", "editor.background": "#101010", },
      "tokenColors": [
        { "scope": "comment", "settings": { "foreground": "#6A9955" } },
        { "scope": ["keyword", "storage.type"], "settings": { "foreground": "#569CD6" } },
        { "scope": "keyword.control", "settings": { "foreground": "#C586C0" } }, /* the last word */
        { "scope": "string, string.quoted", "settings": { "foreground": "#CE9178", }, },
        { "scope": "meta.block variable", "settings": { "foreground": "#FF0000" } },
        { "scope": "variable", "settings": { "foreground": "#ccc" } },
        { "scope": "string.url", "settings": { "foreground": "#123456" }, "name": "has // and /* inside" },
      ],
    }`;
    const theme = importTheme(json, "night.json");
    expect(theme.name).toBe("Night");
    expect(theme.dark).toBe(true);
    expect(theme.id).toMatch(/^imported-/);
    expect(theme.colors).toEqual({
      comment: "#6a9955",
      // The more particular scope wins for keywords.
      keyword: "#c586c0",
      string: "#ce9178",
      // Variables match the text colour, so are left out; the nested rule is ignored.
    });
  });

  it("shows see-through colours as they look over the background", () => {
    const json = `{
      "type": "dark", "colors": { "editor.foreground": "#F5F5F5", "editor.background": "#191919" },
      "tokenColors": [{ "scope": "comment", "settings": { "foreground": "#F5F5F599" } }]
    }`;
    expect(importTheme(json, "cursor.json").colors).toEqual({ comment: "#9d9d9d" });
  });

  it("reads a TextMate theme", () => {
    const plist = `<?xml version="1.0" encoding="UTF-8"?>
      <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
      <plist version="1.0"><dict>
        <key>name</key><string>Paper &amp; Ink</string>
        <key>settings</key><array>
          <dict><key>settings</key><dict>
            <key>background</key><string>#FFFFFF</string><key>foreground</key><string>#333333</string>
          </dict></dict>
          <dict><key>scope</key><string>entity.name.function, support.function</string>
            <key>settings</key><dict><key>foreground</key><string>#4078F2</string></dict></dict>
          <dict><key>scope</key><string>constant</string>
            <key>settings</key><dict><key>foreground</key><string>#986801FF</string></dict></dict>
          <dict><key>isBold</key><true/><key>scope</key><string>comment</string>
            <key>settings</key><dict/></dict>
        </array>
      </dict></plist>`;
    const theme = importTheme(plist, "paper.tmTheme");
    expect(theme.name).toBe("Paper & Ink");
    expect(theme.dark).toBe(false);
    expect(theme.colors).toEqual({ function: "#4078f2", number: "#986801" });
  });

  it("reads an Xcode theme", () => {
    const plist = `<?xml version="1.0" encoding="UTF-8"?>
      <plist version="1.0"><dict>
        <key>DVTSourceTextBackground</key><string>0.1 0.1 0.12 1</string>
        <key>DVTSourceTextSyntaxColors</key><dict>
          <key>xcode.syntax.plain</key><string>1 1 1 0.85</string>
          <key>xcode.syntax.comment</key><string>0.423 0.475 0.525 1</string>
          <key>xcode.syntax.keyword</key><string>0.988 0.373 0.639 1</string>
          <key>xcode.syntax.identifier.function.system</key><string>0.631 0.404 0.902 1</string>
        </dict>
      </dict></plist>`;
    const theme = importTheme(plist, "Midnight.xccolortheme");
    expect(theme.name).toBe("Midnight");
    expect(theme.dark).toBe(true);
    expect(theme.colors).toEqual({ comment: "#6c7986", keyword: "#fc5fa3", tag: "#fc5fa3", function: "#a167e6" });
  });

  it("refuses files that are not themes, saying why", () => {
    expect(() => importTheme("not a theme", "notes.txt")).toThrow(THEME_FILE_HELP);
    expect(() => importTheme("<html><body>hi</body></html>", "page.html")).toThrow(THEME_FILE_HELP);
    expect(() => importTheme('{"name": "Base", "include": "./other.json"}', "a.json")).toThrow(NO_COLORS_HELP);
  });
});
