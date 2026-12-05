import { describe, expect, it, vi } from "vitest";
import { coalesced } from "./coalesce";

/** A task whose runs each wait until the test finishes them, in order. */
function controlledTask() {
    const finishers: ((value: number) => void)[] = [];
    const failers: ((error: Error) => void)[] = [];
    let runs = 0;
    const task = vi.fn(() => {
        const run = ++runs;
        return new Promise<number>((resolve, reject) => {
            finishers.push(() => resolve(run));
            failers.push(reject);
        });
    });
    return {
        task,
        finish: (run: number) => finishers[run - 1](run),
        fail: (run: number, error: Error) => failers[run - 1](error),
    };
}

describe("coalesced", () => {
    it("runs at once when idle", async () => {
        const { task, finish } = controlledTask();
        const run = coalesced(task);

        const first = run();
        expect(task).toHaveBeenCalledTimes(1);
        finish(1);

        await expect(first).resolves.toBe(1);
    });

    it("waits for the current run before running again", async () => {
        const { task, finish } = controlledTask();
        const run = coalesced(task);

        run();
        const second = run();
        expect(task).toHaveBeenCalledTimes(1);

        finish(1);
        await vi.waitFor(() => expect(task).toHaveBeenCalledTimes(2));
        finish(2);
        await expect(second).resolves.toBe(2);
    });

    it("collapses calls during a run into one more run", async () => {
        const { task, finish } = controlledTask();
        const run = coalesced(task);

        run();
        const later = [run(), run(), run()];
        finish(1);
        await vi.waitFor(() => expect(task).toHaveBeenCalledTimes(2));
        finish(2);

        // Each later call sees a run that started after it was made.
        await expect(Promise.all(later)).resolves.toEqual([2, 2, 2]);
        expect(task).toHaveBeenCalledTimes(2);
    });

    it("runs again after a run fails", async () => {
        const { task, finish, fail } = controlledTask();
        const run = coalesced(task);

        const first = run();
        const second = run();
        fail(1, new Error("offline"));
        await expect(first).rejects.toThrow("offline");

        await vi.waitFor(() => expect(task).toHaveBeenCalledTimes(2));
        finish(2);
        await expect(second).resolves.toBe(2);
    });

    it("runs at once again once idle", async () => {
        const { task, finish } = controlledTask();
        const run = coalesced(task);
        run();
        finish(1);
        await vi.waitFor(() => expect(task).toHaveBeenCalledTimes(1));
        await Promise.resolve();

        const next = run();
        await vi.waitFor(() => expect(task).toHaveBeenCalledTimes(2));
        finish(2);
        await expect(next).resolves.toBe(2);
    });
});
