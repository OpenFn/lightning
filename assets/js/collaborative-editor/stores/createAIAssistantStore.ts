/**
 * # AIAssistantStore
 *
 * Manages AI Assistant state including connection, messages, and session context.
 * Follows the useSyncExternalStore + Immer pattern used across the collaborative editor.
 *
 * ## Core Principles:
 * - Immer for referentially stable state updates
 * - Command Query Separation (CQS) for predictable state mutations
 * - Phoenix Channel integration for real-time AI responses
 * - Supports two modes: job_code and workflow_template
 *
 * ## Update Pattern:
 *
 * ### Pattern 3: Direct Immer → Notify (Local State Only)
 * **When to use**: All AI state updates (messages, connection state)
 * **Flow**: Direct Immer update → React notification
 * **Benefits**: Immediate response, simple implementation
 *
 * ```typescript
 * // Example: Add new AI message
 * const addMessage = (message: Message) => {
 *   state = produce(state, draft => {
 *     draft.messages.push(message);
 *     draft.isLoading = false;
 *   });
 *   notify('addMessage');
 * };
 * ```
 *
 * ## Architecture Notes:
 * - State is local to each user (not synchronized via Y.Doc)
 * - Phoenix Channel provides real-time updates from backend
 * - Store is created once per CollaborativeEditor instance
 * - Channel connection managed by useAIAssistantChannel hook
 */

/**
 * ## Redux DevTools Integration
 *
 * This store integrates with Redux DevTools for debugging.
 *
 * **Features:**
 * - Real-time state inspection
 * - Message history tracking
 * - Connection state monitoring
 * - Action replay for debugging
 *
 * **Note:** DevTools is automatically disabled in production builds.
 */

import { produce } from 'immer';
import type { PhoenixChannelProvider } from 'y-phoenix-channel';

import _logger from '#/utils/logger';

import type {
  AIAssistantState,
  AIAssistantStore,
  ConnectionState,
  JobCodeContext,
  Message,
  MessageStatus,
  ResponseSegment,
  Session,
  SessionListResponse,
  SessionSummary,
  SessionType,
  WorkflowTemplateContext,
} from '../types/ai-assistant';

import { createWithSelector } from './common';
import { wrapStoreWithDevTools } from './devtools';

import { clearWorkflowDiffCaches } from '../utils/workflowDiff';

const logger = _logger.ns('AIAssistantStore').seal();

/**
 * Creates an AI Assistant store instance
 */
/**
 * How many replies keep their streamed snapshots. Each holds a full workflow
 * YAML per mutation, so this is the difference between a bounded cost and
 * tens of megabytes across a long session.
 */
const MAX_RETAINED_SNAPSHOT_MESSAGES = 10;

export const createAIAssistantStore = (): AIAssistantStore => {
  let state: AIAssistantState = produce(
    {
      connectionState: 'disconnected' as ConnectionState,
      connectionError: undefined,
      sessionId: null,
      sessionType: null,
      messages: [],
      isLoading: false,
      isSending: false,
      streamingContent: null,
      streamingStatus: null,
      streamingChanges: null,
      streamingSegments: [],
      streamingSnapshots: [],
      snapshotsByMessageId: {},
      streamingApply: null,
      appliedCanvasYaml: null,
      detachedRunId: null,
      sessionList: [],
      sessionListLoading: false,
      sessionListPagination: null,
      jobCodeContext: null,
      workflowTemplateContext: null,
    } as AIAssistantState,
    draft => draft
  );

  const listeners = new Set<() => void>();

  const devtools = wrapStoreWithDevTools({
    name: 'AIAssistantStore',
    excludeKeys: [],
    maxAge: 100,
  });

  const notify = (actionName: string = 'stateChange') => {
    devtools.notifyWithAction(actionName, () => state);
    listeners.forEach(listener => {
      listener();
    });
  };

  const subscribe = (listener: () => void) => {
    listeners.add(listener);
    return () => listeners.delete(listener);
  };

  const getSnapshot = (): AIAssistantState => state;

  const withSelector = createWithSelector(getSnapshot);

  /**
   * Connect to AI Assistant session
   * Creates a new session or reconnects to an existing one
   */
  const connect = (
    sessionType: SessionType,
    context: JobCodeContext | WorkflowTemplateContext,
    sessionId?: string
  ) => {
    state = produce(state, draft => {
      draft.connectionState = 'connecting';
      draft.sessionType = sessionType;
      draft.sessionId = sessionId ?? null;
      draft.connectionError = undefined;

      if (sessionType === 'job_code') {
        draft.jobCodeContext = context as JobCodeContext;
        draft.workflowTemplateContext = null;
      } else {
        draft.workflowTemplateContext = context as WorkflowTemplateContext;
        draft.jobCodeContext = null;
      }
    });

    notify('connect');
  };

  /**
   * Disconnect from AI Assistant session
   * Note: Preserves session data (sessionId, messages) so they persist across reconnects
   */
  const disconnect = () => {
    state = produce(state, draft => {
      draft.connectionState = 'disconnected';
      draft.isLoading = false;
      draft.isSending = false;
      draft.streamingContent = null;
      draft.streamingStatus = null;
      draft.streamingChanges = null;
      draft.streamingSegments = [];
      draft.streamingSnapshots = [];
    });

    notify('disconnect');
  };

  /**
   * Mark the store as currently sending a message.
   * Updates UI state (isSending, isLoading) to show loading indicators.
   * The actual message sending is handled by the channel registry.
   */
  const setMessageSending = () => {
    state = produce(state, draft => {
      draft.isSending = true;
      draft.isLoading = true;
    });

    notify('setMessageSending');
  };

  /**
   * Retry a failed message
   */
  const retryMessage = (messageId: string) => {
    state = produce(state, draft => {
      const message = draft.messages.find(m => m.id === messageId);
      if (message) {
        message.status = 'pending';
        draft.isLoading = true;
      }
    });

    notify('retryMessage');
  };

  /**
   * Clear session and start fresh
   * Forces creation of a new session by clearing sessionId and messages
   */
  const clearSession = () => {
    clearWorkflowDiffCaches();
    state = produce(state, draft => {
      draft.sessionId = null;
      draft.messages = [];
      draft.isLoading = false;
      draft.isSending = false;
      draft.streamingContent = null;
      draft.streamingStatus = null;
      draft.streamingChanges = null;
      draft.streamingSegments = [];
      draft.streamingSnapshots = [];
      draft.snapshotsByMessageId = {};
      draft.streamingApply = null;
      draft.appliedCanvasYaml = null;
    });

    notify('clearSession');
  };

  /**
   * Load an existing session by ID
   * Switches to the specified session
   */
  const loadSession = (sessionId: string) => {
    clearWorkflowDiffCaches();
    state = produce(state, draft => {
      draft.connectionState = 'connecting';
      draft.sessionId = sessionId;
      draft.messages = [];
      draft.streamingContent = null;
      draft.streamingStatus = null;
      // Left behind, the auto-apply effect can re-run against the previous
      // session's workflow and import it onto this canvas.
      draft.streamingChanges = null;
      draft.streamingSegments = [];
      draft.streamingSnapshots = [];
      draft.snapshotsByMessageId = {};
      draft.isLoading = true;
      draft.streamingApply = null;
      draft.appliedCanvasYaml = null;
    });

    notify('loadSession');
  };

  /**
   * Update job context (adaptor, body, name) for an active session
   * This notifies the AI of changes to the job being edited
   */
  const updateContext = (context: Partial<JobCodeContext>) => {
    state = produce(state, draft => {
      if (draft.jobCodeContext) {
        if (context.job_adaptor !== undefined) {
          draft.jobCodeContext.job_adaptor = context.job_adaptor;
        }
        if (context.job_body !== undefined) {
          draft.jobCodeContext.job_body = context.job_body;
        }
        if (context.job_name !== undefined) {
          draft.jobCodeContext.job_name = context.job_name;
        }
      }
    });

    notify('updateContext');
  };

  /**
   * Load session list via HTTP API (used when no channel connection)
   * When a channel IS connected, the channel's loadSessions should be used instead
   *
   * @param options.offset - Number of sessions to skip (for pagination)
   * @param options.limit - Number of sessions to fetch (default: 20)
   * @param options.append - If true, append to existing list; if false, replace (default: false)
   */
  const loadSessionList = async (
    options: { offset?: number; limit?: number; append?: boolean } = {}
  ) => {
    const { offset = 0, limit = 20, append = false } = options;

    state = produce(state, draft => {
      draft.sessionListLoading = true;
    });
    notify('loadSessionList');

    try {
      const sessionType = state.sessionType;
      const jobContext = state.jobCodeContext;
      const workflowContext = state.workflowTemplateContext;

      if (!sessionType || (!jobContext && !workflowContext)) {
        logger.warn('Cannot load sessions: no session type or context', {
          sessionType,
          hasJobContext: !!jobContext,
          hasWorkflowContext: !!workflowContext,
        });
        state = produce(state, draft => {
          draft.sessionList = [];
          draft.sessionListPagination = {
            total_count: 0,
            has_next_page: false,
            has_prev_page: false,
          };
          draft.sessionListLoading = false;
        });
        notify('_setSessionList');
        return;
      }

      const params = new URLSearchParams();
      params.append('session_type', sessionType);
      params.append('offset', offset.toString());
      params.append('limit', limit.toString());

      if (sessionType === 'job_code' && jobContext) {
        params.append('job_id', jobContext.job_id);
      } else if (sessionType === 'workflow_template' && workflowContext) {
        params.append('project_id', workflowContext.project_id);
        if (workflowContext.workflow_id) {
          params.append('workflow_id', workflowContext.workflow_id);
        }
      }

      const response = await fetch(
        `/api/ai_assistant/sessions?${params.toString()}`
      );

      if (!response.ok) {
        throw new Error(`HTTP ${response.status}: ${response.statusText}`);
      }

      const data = (await response.json()) as SessionListResponse;

      if (append) {
        _appendSessionList(data);
      } else {
        _setSessionList(data);
      }
    } catch (error) {
      logger.error('Failed to load sessions via HTTP', { error });
      state = produce(state, draft => {
        if (!append) {
          draft.sessionList = [];
        }
        draft.sessionListPagination = {
          total_count: 0,
          has_next_page: false,
          has_prev_page: false,
        };
        draft.sessionListLoading = false;
      });
      notify('_setSessionList');
    }
  };

  /**
   * Clear session data (used when stored session is invalid)
   * @internal Called by useAIAssistantChannel hook
   */
  const _clearSession = () => {
    state = produce(state, draft => {
      draft.sessionId = null;
      draft.messages = [];
    });

    notify('_clearSession');
  };

  /**
   * Update connection state
   * @internal Called by useAIAssistantChannel hook
   */
  const _setConnectionState = (
    connectionState: ConnectionState,
    error?: string
  ) => {
    state = produce(state, draft => {
      draft.connectionState = connectionState;
      draft.connectionError = error;

      if (connectionState === 'connected') {
        draft.isSending = false;
      }
    });

    notify('_setConnectionState');
  };

  /**
   * Set session data after successful connection
   * @internal Called by useAIAssistantChannel hook
   */
  const _setSession = (session: Session) => {
    state = produce(state, draft => {
      draft.sessionId = session.id;
      draft.sessionType = session.session_type;
      draft.messages = session.messages;

      // Keep isLoading true if there are any messages being processed
      const hasProcessingMessages = session.messages.some(
        m => m.status === 'processing' || m.status === 'pending'
      );

      draft.isLoading = hasProcessingMessages;
      draft.isSending = false;
    });

    notify('_setSession');
  };

  /**
   * Add a new message (from user or AI)
   * @internal Called by useAIAssistantChannel hook
   */
  const _addMessage = (message: Message) => {
    // Deduplicate - don't add if message already exists
    const exists = state.messages.some(m => m.id === message.id);
    if (exists) {
      return;
    }

    state = produce(state, draft => {
      draft.messages.push(message);

      draft.isSending = false;

      if (message.role === 'assistant') {
        if (message.status === 'success' || message.status === 'error') {
          draft.isLoading = false;
          draft.streamingContent = null;
          draft.streamingStatus = null;
          draft.streamingChanges = null;
          const streamedSegmentCount = draft.streamingSegments.length;
          draft.streamingSegments = [];
          // Hand the streamed snapshots to the id the server just assigned,
          // so the settled message renders the same per-status diffs it did
          // a moment ago instead of collapsing to one whole-message diff.
          //
          // Their indices count the timeline this client built. The server
          // drops invalid segments and truncates long ones, so if its
          // timeline is a different length the indices no longer line up and
          // the blocks would jump to the wrong status at exactly the moment
          // this is meant to be seamless. Fall back to the whole-message
          // diff rather than show them against the wrong statuses.
          const serverSegments = message.response_segments?.length ?? 0;
          if (
            draft.streamingSnapshots.length > 0 &&
            serverSegments === streamedSegmentCount
          ) {
            // Evict only when actually storing something. Doing it up front
            // meant a plain-text reply, which retains nothing, still dropped
            // the oldest reply's snapshots and quietly sent it back to the
            // whole-message diff. Each entry holds a full workflow YAML per
            // mutation, so the cap is what keeps a long session bounded.
            const retained = Object.keys(draft.snapshotsByMessageId);
            if (retained.length >= MAX_RETAINED_SNAPSHOT_MESSAGES) {
              retained
                .slice(0, retained.length - MAX_RETAINED_SNAPSHOT_MESSAGES + 1)
                .forEach(id => delete draft.snapshotsByMessageId[id]);
            }
            draft.snapshotsByMessageId[message.id] = draft.streamingSnapshots;
          }
          draft.streamingSnapshots = [];
        } else if (message.status === 'processing') {
          draft.isLoading = true;
        }
      } else if (message.role === 'user' && message.status === 'error') {
        // Clear loading state for user messages with error status
        // (e.g., when quota limit is exceeded)
        draft.isLoading = false;
      }
    });

    notify('_addMessage');
  };

  /**
   * Update message status
   * @internal Called by useAIAssistantChannel hook
   */
  const _updateMessageStatus = (
    messageId: string,
    status: MessageStatus,
    failureMessage?: string
  ) => {
    state = produce(state, draft => {
      const message = draft.messages.find(m => m.id === messageId);
      if (message) {
        message.status = status;

        if (failureMessage) {
          message.failure_message = failureMessage;
        }

        if (status === 'success' || status === 'error') {
          draft.isLoading = false;
        }
        if (status === 'error') {
          draft.streamingContent = null;
          draft.streamingStatus = null;
          draft.streamingSegments = [];
          draft.streamingSnapshots = [];
        }
        if (status === 'processing') {
          draft.isLoading = true;
        }
      }
    });

    notify('_updateMessageStatus');
  };

  /**
   * Set session list from backend response
   * @internal Called by useAIAssistantChannel hook
   */
  const _setSessionList = (response: SessionListResponse) => {
    state = produce(state, draft => {
      draft.sessionList = response.sessions;
      draft.sessionListPagination = response.pagination;
      draft.sessionListLoading = false;
    });

    notify('_setSessionList');
  };

  /**
   * Append sessions to existing session list
   * @internal Used for pagination (load more)
   */
  const _appendSessionList = (response: SessionListResponse) => {
    state = produce(state, draft => {
      const existingIds = new Set(draft.sessionList.map(s => s.id));
      const newSessions = response.sessions.filter(s => !existingIds.has(s.id));
      draft.sessionList.push(...newSessions);
      draft.sessionListPagination = response.pagination;
      draft.sessionListLoading = false;
    });

    notify('_appendSessionList');
  };

  /**
   * Clear session list
   * Used when switching modes or jobs to prevent showing stale sessions
   * @internal
   */
  const _clearSessionList = () => {
    state = produce(state, draft => {
      draft.sessionList = [];
      draft.sessionListPagination = null;
      draft.sessionListLoading = false;
    });

    notify('_clearSessionList');
  };

  /**
   * Prepend a new session to the session list
   * Used when another user creates a new session (via workflow channel broadcast)
   * @internal
   */
  const _prependSession = (session: SessionSummary) => {
    state = produce(state, draft => {
      // Only add if not already in the list and list has been loaded
      // (sessionListPagination being set indicates the list was loaded)
      const exists = draft.sessionList.some(s => s.id === session.id);
      const listIsLoaded = draft.sessionListPagination !== null;

      if (!exists && listIsLoaded) {
        draft.sessionList.unshift(session);
        // Update pagination count
        draft.sessionListPagination!.total_count += 1;
      }
    });

    notify('_prependSession');
  };

  /**
   * Initialize context without changing connection state
   * Used by registry pattern to set context before channel connection
   * Unlike connect(), this does NOT set connectionState to 'connecting'
   * @internal
   */
  const _initializeContext = (
    sessionType: SessionType,
    context: JobCodeContext | WorkflowTemplateContext
  ) => {
    state = produce(state, draft => {
      draft.sessionType = sessionType;

      if (sessionType === 'job_code') {
        draft.jobCodeContext = context as JobCodeContext;
        draft.workflowTemplateContext = null;
      } else {
        draft.workflowTemplateContext = context as WorkflowTemplateContext;
        draft.jobCodeContext = null;
      }
    });

    notify('_initializeContext');
  };

  /**
   * Set the processing state for collaborative sessions
   * When true, blocks input for all users viewing the session
   * @internal Called by channel registry when receiving processing broadcasts
   */
  const _setProcessingState = (isProcessing: boolean) => {
    state = produce(state, draft => {
      draft.isLoading = isProcessing;
      if (!isProcessing) {
        draft.isSending = false;
      }
    });

    notify('_setProcessingState');
  };

  const _appendStreamingChunk = (content: string) => {
    state = produce(state, draft => {
      draft.streamingContent = (draft.streamingContent || '') + content;

      // streamingContent stays the flat source of truth; the timeline is a
      // parallel view of the same text, split by status segments.
      const lastSegment = draft.streamingSegments.at(-1);
      if (lastSegment && lastSegment.type === 'text') {
        lastSegment.content += content;
      } else {
        draft.streamingSegments.push({ type: 'text', content });
      }
    });
    notify('_appendStreamingChunk');
  };

  /**
   * Append a status segment to the streaming timeline. Only the channel
   * registry's char drain may call this — that is what keeps wire order.
   * @internal
   */
  const _appendStreamingSegment = (segment: ResponseSegment) => {
    state = produce(state, draft => {
      draft.streamingSegments.push(segment);
    });
    notify('_appendStreamingSegment');
  };

  /**
   * Record a workflow YAML snapshot at its position in the segment timeline.
   *
   * Pinned to the current segment count, which is the index of the status
   * segment that describes this change once it drains — Apollo sends the
   * snapshot immediately before its settled status. Consecutive identical
   * snapshots are collapsed: Apollo re-sends the whole document on every
   * mutation, and a tool that changed nothing would otherwise hang an
   * empty diff under a status line.
   */
  const _appendStreamingSnapshot = (yaml: string) => {
    if (state.streamingSnapshots.at(-1)?.yaml === yaml) return;
    state = produce(state, draft => {
      draft.streamingSnapshots.push({
        yaml,
        segmentIndex: draft.streamingSegments.length,
      });
    });
    notify('_appendStreamingSnapshot');
  };

  const setStreamingStatus = (text: string | null) => {
    state = produce(state, draft => {
      draft.streamingStatus = text;
    });
    notify('setStreamingStatus');
  };

  const _setStreamingChanges = (changes: Record<string, unknown>) => {
    state = produce(state, draft => {
      draft.streamingChanges = changes;
      // Clear status once changes arrive
      draft.streamingStatus = null;
    });
    notify('_setStreamingChanges');
  };

  const _clearStreaming = () => {
    state = produce(state, draft => {
      draft.streamingContent = null;
      draft.streamingStatus = null;
      draft.streamingChanges = null;
      draft.streamingSegments = [];
      draft.streamingSnapshots = [];
    });
    notify('_clearStreaming');
  };

  /**
   * Record that a workflow YAML was successfully imported to the canvas
   * during streaming, so the auto-apply of the final new_message can skip
   * the duplicate import when it carries the same YAML.
   *
   * Deliberately NOT cleared by _clearStreaming or disconnect: the final
   * message may arrive after the stream ends (or after a reconnect), and
   * the skip must still happen then. Cleared when the session changes or
   * when the next final message with code is processed.
   * @internal Called by useAIWorkflowApplications after a streaming import
   */
  const _setStreamingApply = (yaml: string) => {
    state = produce(state, draft => {
      draft.streamingApply = { yaml, saveFailed: false };
    });
    notify('_setStreamingApply');
  };

  /**
   * Mark whether the post-import auto-save of a streaming apply failed
   * (a save is still owed). No-op when no streaming apply is pending, so
   * callers on shared save paths don't need to know whether the current
   * apply came from streaming.
   * @internal Called by useAIWorkflowApplications save/retry paths
   */
  const _setStreamingApplySaveFailed = (saveFailed: boolean) => {
    if (!state.streamingApply) return;

    state = produce(state, draft => {
      if (draft.streamingApply) {
        draft.streamingApply.saveFailed = saveFailed;
      }
    });
    notify('_setStreamingApplySaveFailed');
  };

  /**
   * Clear the pending streaming apply record.
   * @internal Called by useAIWorkflowApplications on session load and when
   * the next final message with code is processed
   */
  const _clearStreamingApply = () => {
    if (!state.streamingApply) return;

    state = produce(state, draft => {
      draft.streamingApply = null;
    });
    notify('_clearStreamingApply');
  };

  /**
   * Record the canvas as it stands after an assistant import, so undo can
   * tell whether the workflow has been edited since.
   * @internal Called by useAppliedCanvas after a successful import
   */
  const _setAppliedCanvasYaml = (yaml: string | null) => {
    state = produce(state, draft => {
      draft.appliedCanvasYaml = yaml;
    });
    notify('_setAppliedCanvasYaml');
  };

  const setDetachedRunId = (runId: string | null) => {
    state = produce(state, draft => {
      draft.detachedRunId = runId;
    });
    notify('setDetachedRunId');
  };

  /**
   * Connect to workflow channel to listen for AI session creation events.
   * When another user creates an AI session, we receive the event and update
   * our session list if it matches the current context.
   * @internal Called by StoreProvider when channel is connected
   */
  const _connectChannel = (channelProvider: PhoenixChannelProvider) => {
    const channel = channelProvider.channel;

    const aiSessionCreatedHandler = (data: unknown) => {
      const payload = data as { session: SessionSummary };
      logger.debug(
        'Received ai_session_created from workflow channel',
        payload
      );

      // Only add if we're viewing the session list (no active session)
      // and the session matches the current context
      const currentState = state;

      if (!currentState.sessionId && payload.session) {
        // Check if session matches current mode/context
        const matchesContext =
          (currentState.sessionType === 'job_code' &&
            payload.session.session_type === 'job_code') ||
          (currentState.sessionType === 'workflow_template' &&
            payload.session.session_type === 'workflow_template');

        if (matchesContext) {
          _prependSession(payload.session);
        }
      }
    };

    channel.on('ai_session_created', aiSessionCreatedHandler);

    // Return cleanup function
    return () => {
      channel.off('ai_session_created', aiSessionCreatedHandler);
    };
  };

  devtools.connect();

  return {
    // Core store interface
    subscribe,
    getSnapshot,
    withSelector,

    // Commands
    connect,
    disconnect,
    setMessageSending,
    retryMessage,
    clearSession,
    loadSession,
    loadSessionList,
    updateContext,
    setDetachedRunId,

    // Internal updates (prefixed with _)
    _setConnectionState,
    _setSession,
    _clearSession,
    _clearSessionList,
    _prependSession,
    _addMessage,
    _updateMessageStatus,
    _setSessionList,
    _appendSessionList,
    _initializeContext,
    _setProcessingState,
    _appendStreamingChunk,
    _appendStreamingSegment,
    setStreamingStatus,
    _appendStreamingSnapshot,
    _setStreamingChanges,
    _clearStreaming,
    _setStreamingApply,
    _setStreamingApplySaveFailed,
    _setAppliedCanvasYaml,
    _clearStreamingApply,
    _connectChannel,
  };
};

export type AIAssistantStoreInstance = ReturnType<
  typeof createAIAssistantStore
>;
