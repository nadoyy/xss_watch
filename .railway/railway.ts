import { defineRailway, preserve, project, service } from "railway/iac";
// This repository manages only its own resources in the environment. Other
// repositories export their own partial name.
// See https://docs.railway.com/infrastructure-as-code#multi-repo-projects
export const partial = "xsswatch";
export default defineRailway(() => {
  const xsswatch = service("xsswatch", {
    build: { buildEnvironment: "V3", builder: "DOCKERFILE", dockerfilePath: "Dockerfile" },
    replicas: { "iad": 1 },
    env: { MODE: preserve(), OUT_DIR: preserve(), TARGET: preserve(), TG_BOT_TOKEN: preserve(), TG_CHAT_ID: preserve(), TG_STATE_DIR: preserve(), TG_TEST: preserve() },
  });

  return project("xsswatch", {
    variables: { managed: true },
    resources: [xsswatch],
  });
});
