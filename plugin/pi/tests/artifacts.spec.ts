import { expect, test } from "bun:test";
import { artifactNote, artifactsOf } from "../../shared/artifacts";

const SHA = "0123456789abcdef".repeat(4);
const entries = (...names: string[]) =>
  names.map((name) => ({ name, size: 1536 }));

test("lists only packages, sorted, with the checksum beside them", async () => {
  const files = entries(
    "b.zip",
    "b.zip.sha256",
    "SHA256SUMS",
    "a.run",
    "c.tar.gz",
    "c.tar.gz.sha256",
  );
  const read = async (name: string) =>
    name.startsWith("b") ? `${SHA}  b.zip\n` : "not a checksum";
  expect(await artifactsOf(files, read)).toEqual([
    { name: "a.run", bytes: 1536, sha256: null },
    { name: "b.zip", bytes: 1536, sha256: SHA },
    { name: "c.tar.gz", bytes: 1536, sha256: null },
  ]);
});

test("a checksum file that cannot be read counts as missing", async () => {
  const read = () => Promise.reject(new Error("EACCES"));
  expect(await artifactsOf(entries("a.run", "a.run.sha256"), read)).toEqual([
    { name: "a.run", bytes: 1536, sha256: null },
  ]);
});

test("the note has a readable size and the start of the checksum", () => {
  expect(artifactNote({ name: "a.run", bytes: 1536, sha256: SHA })).toBe(
    "1.5 KiB  sha256 0123456789ab…",
  );
  expect(artifactNote({ name: "a.run", bytes: 12, sha256: null })).toBe(
    "12 bytes  no checksum",
  );
});
