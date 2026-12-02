import assert from "node:assert/strict";
import test from "node:test";
import { greet } from "../src/index.ts";

test("greet returns expected message", () => {
  assert.equal(greet("world"), "Hello from {{PROJECT_NAME}}, world!");
});
