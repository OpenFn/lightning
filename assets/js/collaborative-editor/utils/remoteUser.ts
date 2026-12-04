/**
 * Remote awareness data
 *
 * Helpers for turning another client's awareness state into the values the
 * collaborative editor renders.
 */

import type { AwarenessUser } from '../types/awareness';

import { generateUserColor } from './userColor';

/**
 * Normalise the `user` field of an awareness state.
 *
 * The color is derived from the user ID with `generateUserColor`, the same
 * way every client picks it, so a user has the same color on every screen.
 * Returns `null` when the state has no usable user ID.
 */
export function toRemoteUser(raw: unknown): AwarenessUser['user'] | null {
  if (typeof raw !== 'object' || raw === null) return null;

  const { id, name, email } = raw as Record<string, unknown>;
  if (typeof id !== 'string' || id === '') return null;

  return {
    id,
    name: typeof name === 'string' ? name : '',
    email: typeof email === 'string' ? email : '',
    color: generateUserColor(id),
  };
}

/**
 * Serialise a value as a CSS string literal, following the CSSOM
 * "serialize a string" algorithm:
 * https://drafts.csswg.org/cssom/#serialize-a-string
 *
 * Use it wherever text goes into CSS as a string, such as `content:`, so
 * quotes, backslashes and control characters come out as written.
 */
export function cssString(value: string): string {
  let out = '"';
  for (const char of value) {
    const code = char.codePointAt(0)!;
    if (code === 0) {
      out += '�';
    } else if ((code >= 0x1 && code <= 0x1f) || code === 0x7f) {
      out += `\\${code.toString(16)} `;
    } else if (char === '"' || char === '\\') {
      out += `\\${char}`;
    } else {
      out += char;
    }
  }
  return `${out}"`;
}
