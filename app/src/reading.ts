import { invoke } from '@tauri-apps/api/core';

// One reading of a folder (scan, analysis, scoring) that can be stopped. Its commands go through `call`, which hands them the
// job's id, so `stop` ends the ones running with their child processes. After that nothing of it comes back: a stopped call
// never settles, so the code waiting for it simply does not go on and cannot touch the screen of the next folder.
export type Reading = { id: string; on: () => boolean; call: typeof invoke; stop: (opened?: string) => Promise<void> };
export function reading(run: typeof invoke = invoke): Reading {
  const id = crypto.randomUUID();
  let on = true;
  const call = <T,>(cmd: string, args?: Record<string, unknown>) => new Promise<T>((ok, no) => {
    if (on) run<T>(cmd, { ...args, job: id }).then((r) => { if (on) ok(r); }, (e) => { if (on) no(e); });
  });
  return { id, on: () => on, call: call as typeof invoke, stop: async (opened) => { on = false; await run('read_cancel', { job: id, opened }); } };
}
