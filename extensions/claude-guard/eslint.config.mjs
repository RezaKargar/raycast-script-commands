import { defineConfig } from "eslint/config";
import raycastConfig from "@raycast/eslint-config";

export default defineConfig([{ ignores: ["raycast-env.d.ts", "src/lib/script.generated.ts"] }, ...raycastConfig]);
