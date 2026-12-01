// Type-only assertions. The `.test-types.ts` suffix keeps CRA's Jest
// (`*.test.ts` testMatch) from collecting a file that has no runtime tests;
// the production TypeScript build (tsc over src/) still checks the
// assertions below, including the @ts-expect-error line.
import { Tgo } from "./_liberationApi";

// The backend serializes Optional[tuple[str, str]] as a two-string tuple.
const task: Tgo["task"] = ["LORAD", "Anti Air"];

// Keep this fixture honest: a variable-length array must not satisfy Tgo.task.
const variableLengthTask: string[] = ["LORAD", "Anti Air", "unexpected"];
// @ts-expect-error Tgo.task is exactly a two-string tuple, not string[].
const invalidTask: Tgo["task"] = variableLengthTask;

void task;
void invalidTask;
