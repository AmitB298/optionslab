import { defineConfig } from "vite";

export default defineConfig({
  server: {
    host: "' + $BindHost + '",
    port: ' + $Port + ',
    strictPort: true
  }
});
