import { describe, expect, test } from 'vitest';

import {
  cssString,
  toRemoteUser,
} from '../../../js/collaborative-editor/utils/remoteUser';
import {
  generateUserColor,
  USER_COLORS,
} from '../../../js/collaborative-editor/utils/userColor';

describe('toRemoteUser', () => {
  test('derives the color from the user ID', () => {
    const user = toRemoteUser({
      id: 'user-1',
      name: 'Ada',
      email: 'ada@example.com',
      color: 'rebeccapurple',
    });

    expect(user).toEqual({
      id: 'user-1',
      name: 'Ada',
      email: 'ada@example.com',
      color: generateUserColor('user-1'),
    });
    expect(USER_COLORS).toContain(user!.color);
  });

  test('returns null when there is no usable user ID', () => {
    expect(toRemoteUser(undefined)).toBeNull();
    expect(toRemoteUser('not an object')).toBeNull();
    expect(toRemoteUser({ name: 'No ID' })).toBeNull();
    expect(toRemoteUser({ id: '' })).toBeNull();
    expect(toRemoteUser({ id: 42 })).toBeNull();
  });

  test('replaces a name or email that is not a string with an empty one', () => {
    expect(toRemoteUser({ id: 'user-1', name: { x: 1 }, email: 7 })).toEqual({
      id: 'user-1',
      name: '',
      email: '',
      color: generateUserColor('user-1'),
    });
  });
});

describe('cssString', () => {
  test('wraps a plain value in double quotes', () => {
    expect(cssString('Ada Lovelace')).toBe('"Ada Lovelace"');
  });

  test('escapes quotes and backslashes', () => {
    expect(cssString('a"b\\c')).toBe('"a\\"b\\\\c"');
  });

  test('escapes control characters as code points and replaces NUL', () => {
    expect(cssString('a\nb\u007fc\u0000')).toBe('"a\\a b\\7f c�"');
  });

  test('keeps braces and semicolons inside the string', () => {
    expect(cssString('Ada "The Countess"; {Lovelace}')).toBe(
      '"Ada \\"The Countess\\"; {Lovelace}"'
    );
  });

  test('leaves non-ASCII names unchanged', () => {
    expect(cssString('Aïssatou Ndiaye 👋')).toBe('"Aïssatou Ndiaye 👋"');
  });
});
