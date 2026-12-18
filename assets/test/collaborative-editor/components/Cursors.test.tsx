/**
 * Cursors Component Tests
 *
 * The per-user cursor stylesheet is generated from awareness state. These
 * tests check the rules it writes and that names with special characters
 * show as written.
 */

import { render } from '@testing-library/react';
import { beforeEach, describe, expect, test } from 'vitest';
import { Awareness } from 'y-protocols/awareness';
import * as Y from 'yjs';

import { Cursors } from '../../../js/collaborative-editor/components/Cursors';
import { StoreContext } from '../../../js/collaborative-editor/contexts/StoreProvider';
import type { AwarenessStoreInstance } from '../../../js/collaborative-editor/stores/createAwarenessStore';
import { createAwarenessStore } from '../../../js/collaborative-editor/stores/createAwarenessStore';
import { generateUserColor } from '../../../js/collaborative-editor/utils/userColor';

const REMOTE_CLIENT_ID = 4242;

describe('Cursors', () => {
  let awarenessStore: AwarenessStoreInstance;
  let awareness: Awareness;

  beforeEach(() => {
    awarenessStore = createAwarenessStore();
    awareness = new Awareness(new Y.Doc());
    awarenessStore.initializeAwareness(awareness, {
      id: 'local-user',
      name: 'Local User',
      email: 'local@example.com',
      color: generateUserColor('local-user'),
    });
  });

  const setRemoteUser = (user: Record<string, unknown>) => {
    awareness.states.set(REMOTE_CLIENT_ID, { user });
    awareness.meta.set(REMOTE_CLIENT_ID, {
      clock: 1,
      lastUpdated: Date.now(),
    });
    awarenessStore._internal.handleAwarenessChange();
  };

  const renderCursors = () =>
    render(
      <StoreContext.Provider value={{ awarenessStore } as any}>
        <Cursors />
      </StoreContext.Provider>
    );

  const userStylesheet = (container: HTMLElement) => {
    const styles = container.querySelectorAll('style');
    return styles[styles.length - 1];
  };

  test('writes the cursor rules with the color derived from the user ID', () => {
    setRemoteUser({
      id: 'remote-user',
      name: 'Ada Lovelace',
      email: 'ada@example.com',
      color: '#123456',
    });

    const style = userStylesheet(renderCursors().container);
    const color = generateUserColor('remote-user');

    expect(style.textContent).toContain('content: "Ada Lovelace";');
    expect(style.textContent).toContain(`background: ${color};`);
    expect(style.textContent).not.toContain('#123456');
  });

  test('keeps a name with quotes and braces inside its label', () => {
    setRemoteUser({
      id: 'remote-user',
      name: 'Ada "The Countess"; } { Lovelace',
      email: 'ada@example.com',
      color: '#E53935',
    });

    const style = userStylesheet(renderCursors().container);
    const selectors = Array.from(style.sheet!.cssRules).map(
      rule => (rule as CSSStyleRule).selectorText
    );

    expect(selectors).toEqual([
      `.yRemoteSelection-${REMOTE_CLIENT_ID}`,
      `.yRemoteSelectionHead-${REMOTE_CLIENT_ID}`,
      `.yRemoteSelectionHead-${REMOTE_CLIENT_ID}::after`,
      `.yRemoteSelectionHead-${REMOTE_CLIENT_ID}.cursor-at-top::after`,
    ]);
  });

  test('renders a name with angle brackets as text', () => {
    setRemoteUser({
      id: 'remote-user',
      name: 'Ada <ada@example.com></style><b>',
      email: 'ada@example.com',
      color: '#E53935',
    });

    const { container } = renderCursors();

    expect(container.querySelector('b')).toBeNull();
    expect(userStylesheet(container).textContent).toContain(
      'content: "Ada <ada@example.com></style><b>";'
    );
  });
});
