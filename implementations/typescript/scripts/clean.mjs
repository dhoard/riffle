// Removes build output so a rebuild never runs stale compiled files.
import { rmSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
rmSync(join(root, "dist"), { recursive: true, force: true });
rmSync(join(root, "src", "generated"), { recursive: true, force: true });
