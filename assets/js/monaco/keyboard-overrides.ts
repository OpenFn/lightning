import type { editor } from 'monaco-editor';

import type { Monaco } from './index';

/**
 * Adds keyboard shortcut overrides to Monaco Editor to allow external handlers
 * (like KeyboardProvider) to receive Cmd/Ctrl+Enter events.
 *
 * By default, Monaco Editor intercepts certain keyboard shortcuts (like Cmd+Enter)
 * for its own command system. This function overrides those shortcuts to dispatch
 * synthetic KeyboardEvents to the window, allowing your application's keyboard
 * handler system to process them instead.
 *
 * Overridden shortcuts:
 * - Cmd/Ctrl+Enter: Dispatches to window for run/retry actions
 * - Cmd/Ctrl+Shift+Enter: Dispatches to window for force-run actions
 * - Cmd/Ctrl+K: Dispatches to window for AI chat shortcut
 * - Cmd/Ctrl+E (only with `forwardIdeToggle`): Dispatches to window to close
 *   the IDE (Monaco would otherwise use it for "find with selection";
 *   Cmd/Ctrl+F still opens find). Only the IDE's own editor opts in, so other
 *   editors don't open the IDE when Cmd/Ctrl+E is pressed in them.
 *
 * Usage:
 * ```typescript
 * <MonacoEditor
 *   onMount={(editor, monaco) => {
 *     addKeyboardShortcutOverrides(editor, monaco);
 *   }}
 * />
 * ```
 *
 * @param editor - Monaco editor instance
 * @param monaco - Monaco API object
 * @param options.forwardIdeToggle - Also forward Cmd/Ctrl+E to the window
 */
export function addKeyboardShortcutOverrides(
  editor: editor.IStandaloneCodeEditor,
  monaco: Monaco,
  options: { forwardIdeToggle?: boolean } = {}
): void {
  // Detect platform to set correct modifier key
  const isMac = /(Mac|iPhone|iPod|iPad)/i.test(navigator.userAgent);

  // Override Monaco's Cmd/Ctrl+Enter
  editor.addCommand(monaco.KeyMod.CtrlCmd | monaco.KeyCode.Enter, () => {
    const event = new KeyboardEvent('keydown', {
      key: 'Enter',
      code: 'Enter',
      metaKey: isMac,
      ctrlKey: !isMac,
      bubbles: true,
      cancelable: true,
    });
    window.dispatchEvent(event);
  });

  // Override Monaco's Cmd/Ctrl+Shift+Enter
  editor.addCommand(
    monaco.KeyMod.CtrlCmd | monaco.KeyMod.Shift | monaco.KeyCode.Enter,
    () => {
      const event = new KeyboardEvent('keydown', {
        key: 'Enter',
        code: 'Enter',
        metaKey: isMac,
        ctrlKey: !isMac,
        shiftKey: true,
        bubbles: true,
        cancelable: true,
      });
      window.dispatchEvent(event);
    }
  );

  // Override Monaco's Cmd/Ctrl+K (Quick Open) to allow AI chat shortcut
  editor.addCommand(monaco.KeyMod.CtrlCmd | monaco.KeyCode.KeyK, () => {
    const event = new KeyboardEvent('keydown', {
      key: 'k',
      code: 'KeyK',
      metaKey: isMac,
      ctrlKey: !isMac,
      bubbles: true,
      cancelable: true,
    });
    window.dispatchEvent(event);
  });

  if (!options.forwardIdeToggle) return;

  // Override Monaco's Cmd/Ctrl+E (find with selection) so it closes the IDE
  // as it does everywhere else in it
  editor.addCommand(monaco.KeyMod.CtrlCmd | monaco.KeyCode.KeyE, () => {
    const event = new KeyboardEvent('keydown', {
      key: 'e',
      code: 'KeyE',
      metaKey: isMac,
      ctrlKey: !isMac,
      bubbles: true,
      cancelable: true,
    });
    window.dispatchEvent(event);
  });
}
