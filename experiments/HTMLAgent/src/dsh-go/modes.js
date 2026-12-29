// DSH Go 9a2c6fe1 · session-modes.js. Filesystem persistence is handled by the native host.
const BYPASS_MODES = new Set(['bypassPermissions', 'full-access', 'danger-full-access']);
const INTERACTIVE_TOOLS = new Set(['ExitPlanMode', 'AskUserQuestion']);

export const DEFAULT_MODE_OPTION = Object.freeze({ id: 'default', label: 'Default' });
export const SYNTHETIC_BYPASS_OPTION = Object.freeze({ id: 'bypassPermissions', label: 'Bypass permissions' });

export const isBypassMode = mode => typeof mode === 'string' && BYPASS_MODES.has(mode);

/** True only for regular tool permission prompts (never questions or plan approvals). */
export function isAutoApprovablePermission(request) {
  if (!request || typeof request.requestId !== 'string' || !request.requestId) return false;
  if (request.kind === 'plan' || request.kind === 'question') return false;
  if (INTERACTIVE_TOOLS.has(request.toolName) || INTERACTIVE_TOOLS.has(request.displayName)) return false;
  return true;
}

