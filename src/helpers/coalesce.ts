/**
 * Wraps `task` so only one run happens at a time. Calls made during a run
 * collapse into a single run after it, so an older run can never finish
 * after a newer one, and no call is dropped.
 *
 * Each call's promise settles with the first run that started after the call.
 */
export function coalesced<T>(task: () => Promise<T>): () => Promise<T> {
    let running: Promise<T> | null = null;
    let queued: Promise<T> | null = null;

    const start = (): Promise<T> => {
        const run = task().finally(() => {
            running = null;
        });
        running = run;
        return run;
    };

    return () => {
        if (!running) {
            return start();
        }
        // A failed run still lets the queued one go ahead; its caller sees the failure.
        queued ??= running
            .catch(() => {})
            .then(() => {
                queued = null;
                return start();
            });
        return queued;
    };
}
