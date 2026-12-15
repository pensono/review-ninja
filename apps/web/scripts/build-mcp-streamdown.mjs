import { build } from "rolldown";
import path from "node:path";
import { fileURLToPath } from "node:url";

const dir = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(dir, "..");
const input = path.join(root, "src/lib/mcp-streamdown-entry.tsx");
const output = path.join(root, "src/lib/mcp-streamdown.bundle.js");

await build({
  input,
  platform: "browser",
  transform: {
    define: {
      "process.env.NODE_ENV": JSON.stringify("production"),
    },
  },
  onwarn(warning, defaultHandler) {
    if (warning.code === "MODULE_LEVEL_DIRECTIVE") return;
    defaultHandler(warning);
  },
  output: {
    file: output,
    format: "iife",
    name: "ReviewNinjaStreamdown",
    minify: true,
    codeSplitting: false,
  },
});

console.log(`Built ${path.relative(root, output)}`);
