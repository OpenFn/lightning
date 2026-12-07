/**
 * keyboard-overrides tests
 *
 * Monaco claims some shortcuts for its own commands. The overrides re-register
 * them so the keypress reaches the app's KeyboardProvider (tinykeys on window).
 */

import { afterEach, describe, expect, test, vi } from 'vitest';

import { addKeyboardShortcutOverrides } from '../../js/monaco/keyboard-overrides';

// Only the parts of the Monaco API the overrides use
const monaco = {
  KeyMod: { CtrlCmd: 1 << 11, Shift: 1 << 10 },
  KeyCode: { Enter: 3, KeyE: 35, KeyF: 36, KeyK: 41 },
} as any;

function setup(options?: { forwardIdeToggle?: boolean }) {
  const commands = new Map<number, () => void>();
  const editor = {
    addCommand: vi.fn((keybinding: number, handler: () => void) => {
      commands.set(keybinding, handler);
      return null;
    }),
  } as any;

  addKeyboardShortcutOverrides(editor, monaco, options);

  return { commands };
}

describe('addKeyboardShortcutOverrides', () => {
  afterEach(() => {
    vi.restoreAllMocks();
  });

  test('forwards Cmd/Ctrl+E to the window instead of Monaco', () => {
    const { commands } = setup({ forwardIdeToggle: true });
    const handler = commands.get(monaco.KeyMod.CtrlCmd | monaco.KeyCode.KeyE);

    expect(handler).toBeDefined();

    const received: KeyboardEvent[] = [];
    const listener = (e: KeyboardEvent) => received.push(e);
    window.addEventListener('keydown', listener);
    handler!();
    window.removeEventListener('keydown', listener);

    expect(received).toHaveLength(1);
    expect(received[0]).toMatchObject({
      key: 'e',
      code: 'KeyE',
      shiftKey: false,
    });
    // One of the two modifiers, matching the platform
    expect(received[0].metaKey !== received[0].ctrlKey).toBe(true);
  });

  test('leaves Cmd/Ctrl+E to Monaco unless asked, so other editors do not open the IDE', () => {
    const { commands } = setup();

    expect(commands.has(monaco.KeyMod.CtrlCmd | monaco.KeyCode.KeyE)).toBe(
      false
    );
  });

  test('leaves Cmd/Ctrl+F to Monaco, so find still works', () => {
    const { commands } = setup({ forwardIdeToggle: true });

    expect(commands.has(monaco.KeyMod.CtrlCmd | monaco.KeyCode.KeyF)).toBe(
      false
    );
  });
});
