import { AsyncLocalStorage } from 'node:async_hooks';
import restClient from 'dgii-ecf/dist/networking/restClient';

const context = new AsyncLocalStorage<{ signal: AbortSignal; expiresAt: number }>();

// The SDK uses this Axios instance. Every request in the operation shares a
// deadline, so authentication cannot leave a reception POST running unbounded.
restClient.interceptors.request.use(config => {
  const current = context.getStore();
  if (current) {
    current.signal.throwIfAborted();
    config.signal = current.signal;
    config.timeout = Math.max(1, Math.min(30000, current.expiresAt - Date.now()));
  }
  return config;
});

export async function withDgiiDeadline<T>(operation: () => Promise<T>, milliseconds = 65000): Promise<T> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(new Error('DGII_OPERATION_TIMEOUT')), milliseconds);
  try {
    return await context.run({ signal: controller.signal, expiresAt: Date.now() + milliseconds }, operation);
  } finally {
    clearTimeout(timer);
  }
}

export function assertDgiiRequestActive(): void {
  context.getStore()?.signal.throwIfAborted();
}
