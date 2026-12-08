import { useEffect, useState, useRef } from 'react';

import { cn } from '#/utils/cn';

import { Tooltip } from '../../components/Tooltip';
import {
  useAICommands,
  useAIDetachedRunId,
  useAISessionType,
  useAIHasSessionContext,
  useAIHasCompletedSessionLoad,
  useAISessionListCommands,
  useAIWorkflowTemplateContext,
} from '../hooks/useAIAssistant';
import { useSelectedRunId } from '../hooks/useHistory';
import { useContentLocked, useIsNewWorkflow } from '../hooks/useSessionContext';
import { describeLifecycleError } from '../lib/errors';
import { notifications } from '../lib/notifications';
import type { AISkill } from '../types/sessionContext';

import { AlertDialog } from './AlertDialog';
import { ChatInput } from './ChatInput';
import { SessionList } from './SessionList';

interface AIAssistantPanelProps {
  isOpen: boolean;
  onClose?: () => void;
  onNewConversation?: () => void;
  onSessionSelect?: (sessionId: string) => void;
  onShowSessions?: () => void;
  onSendMessage?: (content: string, options?: MessageOptions) => void;
  children?: React.ReactNode;
  sessionId?: string | null;
  messageCount?: number;
  isLoading?: boolean;
  /**
   * Whether this panel is inside a resizable Panel component (IDE mode)
   * or standalone with fixed width (Canvas mode)
   */
  isResizable?: boolean;
  /**
   * Current session type (job_code or workflow_template)
   * Used to show mode-specific UI
   */
  page?: 'job_code' | 'workflow_template' | null;
  /**
   * Load sessions via Phoenix Channel (preferred over HTTP)
   */
  loadSessions?: (offset?: number, limit?: number) => Promise<void>;
  /**
   * Trigger value that when changed, re-focuses the chat input
   */
  focusTrigger?: number;
  /**
   * Connection state for showing loading screen
   */
  connectionState?: 'disconnected' | 'connecting' | 'connected' | 'error';
  /**
   * AI assistant limit information
   */
  aiLimit?: { allowed: boolean; message: string | null } | null;
  /**
   * Switch the current workflow to draft, for the live workflow notice
   */
  switchToDraft?: () => Promise<unknown>;
  /** Skills a leading slash command can invoke */
  skills?: AISkill[];
}

interface MessageOptions {
  attach_logs?: boolean;
  attach_io_data?: boolean;
  follow_run_id?: string;
}

/**
 * AI Assistant Panel Component
 *
 * Full-height right-side panel similar to Google Cloud Assistant.
 * Pushes content to the left when open (not an overlay).
 *
 * Design Specifications:
 * - Positioned on the right side, pushes content left when open
 * - Full viewport height
 * - Resizable in IDE mode, fixed 400px width in Canvas mode
 * - Smooth slide-in/out transitions
 * - No backdrop overlay (content pushes instead of overlaying)
 */
export function AIAssistantPanel({
  isOpen,
  onClose,
  onNewConversation: _onNewConversation,
  onSessionSelect,
  onShowSessions,
  onSendMessage,
  children,
  sessionId,
  messageCount: _messageCount = 0,
  isLoading = false,
  isResizable = false,
  page = null,
  loadSessions: _loadSessions,
  focusTrigger,
  connectionState = 'connected',
  aiLimit = null,
  switchToDraft = () => Promise.resolve(undefined),
  skills,
}: AIAssistantPanelProps) {
  const [view, setView] = useState<'chat' | 'sessions'>(
    sessionId ? 'chat' : 'sessions'
  );
  const [isMenuOpen, setIsMenuOpen] = useState(false);
  const [isAboutOpen, setIsAboutOpen] = useState(false);

  const [internalFocusTrigger, setInternalFocusTrigger] = useState(0);
  const [showSwitchToDraftDialog, setShowSwitchToDraftDialog] = useState(false);
  const prevViewRef = useRef(view);

  // Use hooks to get state from AI Assistant store
  const storeSessionType = useAISessionType();
  const workflowTemplateContext = useAIWorkflowTemplateContext();
  const hasSessionContext = useAIHasSessionContext();
  const hasCompletedSessionLoad = useAIHasCompletedSessionLoad();
  const { loadSessionList } = useAISessionListCommands();
  const selectedRunId = useSelectedRunId();
  const detachedRunId = useAIDetachedRunId();
  const { setDetachedRunId } = useAICommands();
  const isNewWorkflow = useIsNewWorkflow();
  const contentLocked = useContentLocked();

  useEffect(() => {
    if (prevViewRef.current !== view) {
      setInternalFocusTrigger(prev => prev + 1);
    }
    prevViewRef.current = view;
  }, [view]);

  useEffect(() => {
    if (sessionId && view === 'sessions') {
      setView('chat');
    } else if (!sessionId && view === 'chat') {
      setView('sessions');
    }
  }, [sessionId, view]);

  const placeholderText =
    page === 'job_code'
      ? 'Ask me anything about this job...'
      : page === 'workflow_template'
        ? 'Ask me anything about this workflow...'
        : 'Ask me anything...';

  const disabledMessage =
    aiLimit && !aiLimit.allowed && aiLimit.message
      ? aiLimit.message
      : view === 'sessions' && (!hasSessionContext || !hasCompletedSessionLoad)
        ? 'Loading conversations...'
        : view === 'chat' && connectionState !== 'connected'
          ? 'Connecting...'
          : undefined;

  const selectedContextJobId =
    workflowTemplateContext && 'job_id' in workflowTemplateContext
      ? workflowTemplateContext.job_id
      : undefined;

  // Load session list when viewing sessions
  useEffect(() => {
    if (!isOpen || view !== 'sessions' || !storeSessionType) return;

    if (!hasSessionContext) {
      return;
    }

    void loadSessionList();
  }, [
    isOpen,
    view,
    storeSessionType,
    selectedContextJobId,
    hasSessionContext,
    loadSessionList,
  ]);

  // Re-fetch session list when tab becomes visible (handles browser tab sleep)
  useEffect(() => {
    if (!isOpen || view !== 'sessions' || !hasSessionContext) return;

    const handleVisibilityChange = () => {
      if (document.visibilityState === 'visible') {
        void loadSessionList();
      }
    };

    document.addEventListener('visibilitychange', handleVisibilityChange);
    return () => {
      document.removeEventListener('visibilitychange', handleVisibilityChange);
    };
  }, [isOpen, view, hasSessionContext, loadSessionList]);

  const handleShowSessions = () => {
    setView('sessions');
    setIsMenuOpen(false);

    if (onShowSessions) {
      onShowSessions();
    }
  };

  const handleToggleMenu = () => {
    setIsMenuOpen(prev => !prev);
  };

  const handleOpenAbout = () => {
    setIsAboutOpen(true);
    setIsMenuOpen(false);
  };

  const handleConfirmSwitchToDraft = () => {
    void switchToDraft().catch((error: unknown) => {
      notifications.alert({
        title: 'Could not switch to draft',
        description: describeLifecycleError(error),
      });
    });
  };

  const handleSessionSelect = (selectedSessionId: string) => {
    if (onSessionSelect) {
      onSessionSelect(selectedSessionId);
      setView('chat');
    }
  };

  const handleClose = () => {
    if (sessionId) {
      if (onShowSessions) {
        onShowSessions();
      }
    } else if (onClose) {
      onClose();
    }
  };

  useEffect(() => {
    if (!isMenuOpen) return;

    const handleClickOutside = (event: MouseEvent) => {
      const target = event.target as HTMLElement;
      if (
        !target.closest('[data-menu-trigger]') &&
        !target.closest('[data-menu-content]')
      ) {
        setIsMenuOpen(false);
      }
    };

    document.addEventListener('mousedown', handleClickOutside);
    return () => document.removeEventListener('mousedown', handleClickOutside);
  }, [isMenuOpen]);

  return (
    <aside
      data-testid="ai-assistant-panel"
      data-session-type={page || undefined}
      className={cn(
        'h-full flex flex-col overflow-hidden bg-white relative',
        !isResizable && [
          'flex-none border-l border-gray-200',
          'transition-[width,border] duration-300 ease-in-out',
          isOpen ? 'w-[400px]' : 'w-0 border-l-0',
        ]
      )}
      aria-label="AI Assistant"
    >
      <div className="flex-none bg-white shadow-xs border-b border-gray-200">
        <div className="mx-auto px-6 py-6 flex items-center justify-between h-20 text-sm">
          <div className="flex items-center gap-2 min-w-0 flex-1">
            <img src="/images/logo.svg" alt="OpenFn" className="size-6" />
            <div className="min-w-0 flex-1">
              <div className="flex items-center gap-2">
                <h2 className="text-base font-semibold text-gray-900">
                  Assistant
                </h2>
              </div>
            </div>
          </div>
          <div className="flex items-center gap-2">
            <div className="relative">
              <button
                type="button"
                onClick={handleToggleMenu}
                data-menu-trigger
                className={cn(
                  'inline-flex items-center justify-center',
                  'h-8 w-8 rounded-md',
                  'text-gray-500 hover:text-gray-700 hover:bg-gray-100',
                  'focus:outline-none focus:ring-2 focus:ring-offset-2 focus:ring-primary-500',
                  'transition-all duration-150',
                  isMenuOpen && 'bg-gray-100 text-gray-700'
                )}
                aria-label="More options"
                aria-expanded={isMenuOpen}
              >
                <span className="hero-ellipsis-vertical h-5 w-5" />
              </button>
              {isMenuOpen && (
                <div
                  data-menu-content
                  className={cn(
                    'absolute right-0 mt-2 w-64 origin-top-right',
                    'rounded-lg shadow-xl',
                    'bg-white ring-1 ring-gray-900/10',
                    'divide-y divide-gray-100',
                    'z-50',
                    'animate-in fade-in-0 zoom-in-95 duration-100'
                  )}
                >
                  {!isNewWorkflow && (
                    <div className="py-1.5">
                      <button
                        type="button"
                        data-testid="sessions-button"
                        onClick={handleShowSessions}
                        className={cn(
                          'group flex items-center w-full',
                          'px-4 py-2.5 text-sm font-medium',
                          'text-gray-700 hover:bg-gray-50',
                          'transition-colors duration-150',
                          view === 'sessions' &&
                            'bg-primary-50 text-primary-700'
                        )}
                      >
                        <span
                          className={cn(
                            'hero-chat-bubble-left-right h-5 w-5 mr-3',
                            view === 'sessions'
                              ? 'text-primary-600'
                              : 'text-gray-400 group-hover:text-gray-500'
                          )}
                        />
                        <span className="flex-1 text-left">Conversations</span>
                        {view === 'sessions' && (
                          <span className="hero-check h-4 w-4 text-primary-600 ml-2" />
                        )}
                      </button>
                    </div>
                  )}
                  <div className="py-1.5">
                    <button
                      type="button"
                      onClick={handleOpenAbout}
                      className={cn(
                        'group flex items-center w-full',
                        'px-4 py-2.5 text-sm',
                        'text-gray-700 hover:bg-gray-50',
                        'transition-colors duration-150'
                      )}
                    >
                      <span className="hero-information-circle h-5 w-5 mr-3 text-gray-400 group-hover:text-gray-500" />
                      <span>About the AI Assistant</span>
                    </button>
                    <a
                      href="https://www.openfn.org/ai"
                      target="_blank"
                      rel="noopener noreferrer"
                      className={cn(
                        'group flex items-center w-full',
                        'px-4 py-2.5 text-sm',
                        'text-gray-700 hover:bg-gray-50',
                        'transition-colors duration-150'
                      )}
                    >
                      <span className="hero-document-text h-5 w-5 mr-3 text-gray-400 group-hover:text-gray-500" />
                      <span className="flex-1">Responsible AI Policy</span>
                      <span className="hero-arrow-top-right-on-square h-4 w-4 ml-2 text-gray-400 group-hover:text-gray-500" />
                    </a>
                  </div>
                </div>
              )}
            </div>
            {onClose && (
              <Tooltip
                content={
                  sessionId ? 'Close current session' : 'Close assistant'
                }
              >
                <button
                  type="button"
                  onClick={handleClose}
                  className={cn(
                    'inline-flex items-center justify-center',
                    'h-8 w-8 rounded-md',
                    'text-gray-400 hover:text-gray-600 hover:bg-gray-100',
                    'focus:outline-none focus:ring-2 focus:ring-offset-2 focus:ring-primary-500',
                    'transition-all duration-150',
                    'shrink-0'
                  )}
                  aria-label={
                    sessionId ? 'Close current session' : 'Close assistant'
                  }
                >
                  <span className="hero-x-mark h-5 w-5" />
                </button>
              </Tooltip>
            )}
          </div>
        </div>
      </div>

      {/* AI Limit Error Banner */}
      {aiLimit && !aiLimit.allowed && aiLimit.message && (
        <div
          className="flex-none bg-red-50 border-b border-red-200 px-4 py-3"
          role="alert"
        >
          <div className="flex items-start gap-3">
            <span className="hero-exclamation-triangle h-5 w-5 text-red-600 flex-shrink-0 mt-0.5" />
            <div className="flex-1 min-w-0">
              <p className="text-sm text-red-800 font-medium">
                {aiLimit.message}
              </p>
            </div>
          </div>
        </div>
      )}

      {/* Panel Content - Messages or Sessions */}
      <div className="flex-1 overflow-hidden bg-white">
        {view === 'chat' ? (
          <div className="h-full overflow-y-auto">{children}</div>
        ) : (
          <SessionList
            onSessionSelect={handleSessionSelect}
            currentSessionId={sessionId}
          />
        )}
      </div>

      {/* Live workflow notice - the assistant can only edit a draft workflow;
          contentLocked is only ever true for a live workflow outside a
          sandbox, so "switch to draft" is always the right fix */}
      {!isNewWorkflow && contentLocked && (
        <div
          className="flex-none bg-amber-50 border-t border-amber-200 px-4 py-3"
          role="status"
          data-testid="ai-draft-mode-banner"
        >
          <div className="flex items-start gap-3">
            <span className="hero-lock-closed h-5 w-5 text-amber-500 flex-shrink-0 mt-0.5" />
            <div className="flex-1 min-w-0">
              <p className="text-sm text-amber-800">
                The Assistant cannot make changes while this workflow is live.{' '}
                <button
                  type="button"
                  className="font-semibold underline hover:no-underline"
                  onClick={() => setShowSwitchToDraftDialog(true)}
                >
                  Switch to draft
                </button>
              </p>
            </div>
          </div>
        </div>
      )}

      <ChatInput
        onSendMessage={onSendMessage}
        isLoading={isLoading}
        isDisabled={
          (aiLimit && !aiLimit.allowed) ||
          (view === 'chat' && connectionState !== 'connected') ||
          (view === 'sessions' &&
            (!hasSessionContext || !hasCompletedSessionLoad))
        }
        enableAutoFocus={
          isOpen &&
          !isAboutOpen &&
          (view === 'sessions' || connectionState === 'connected')
        }
        focusTrigger={(focusTrigger ?? 0) + internalFocusTrigger}
        placeholder={placeholderText}
        disabledMessage={disabledMessage}
        selectedRunId={selectedRunId}
        detachedRunId={detachedRunId}
        onDetachRun={setDetachedRunId}
        skills={skills}
      />

      {/* About AI Assistant Modal */}
      {isAboutOpen && (
        <div
          className="absolute inset-0 z-50 bg-white flex flex-col"
          role="dialog"
          aria-modal="true"
          aria-labelledby="about-modal-title"
        >
          {/* Modal Header */}
          <div className="flex-none bg-white shadow-xs border-b border-gray-200">
            <div className="mx-auto px-6 py-6 flex items-center justify-between h-20 text-sm">
              <h3
                id="about-modal-title"
                className="text-base font-semibold text-gray-900"
              >
                About the AI Assistant
              </h3>
              <button
                type="button"
                onClick={() => setIsAboutOpen(false)}
                className={cn(
                  'inline-flex items-center justify-center',
                  'h-8 w-8 rounded-md',
                  'text-gray-400 hover:text-gray-600 hover:bg-gray-100',
                  'focus:outline-none focus:ring-2 focus:ring-offset-2 focus:ring-primary-500',
                  'transition-all duration-150'
                )}
                aria-label="Close"
              >
                <span className="hero-x-mark h-5 w-5" />
              </button>
            </div>
          </div>

          {/* Modal Content */}
          <div className="flex-1 overflow-y-auto px-6 py-4 text-sm space-y-4">
            <p>
              The OpenFn AI Assistant helps you build workflows and write job
              code. It can:
            </p>
            <ul className="list-disc list-inside pl-4 space-y-1">
              <li>Generate complete workflow templates</li>
              <li>Write and explain job code for any adaptor</li>
              <li>Debug errors and explain what went wrong</li>
              <li>Answer questions about OpenFn and adaptors</li>
              <li>Suggest improvements to your code</li>
            </ul>
            <p className="text-gray-600">
              Messages are saved unencrypted to the OpenFn database and may be
              monitored for quality control.
            </p>

            <h4 className="font-semibold text-gray-900 pt-2">Usage Tips</h4>
            <ul className="list-disc list-inside pl-4 space-y-1">
              <li>
                Chat sessions are saved to your project and can be revisited
                anytime
              </li>
              <li>
                Press{' '}
                <code className="px-1 py-0.5 bg-gray-100 rounded text-xs font-mono">
                  Enter
                </code>{' '}
                to send,{' '}
                <code className="px-1 py-0.5 bg-gray-100 rounded text-xs font-mono">
                  Shift + Enter
                </code>{' '}
                for a new line
              </li>
              <li>
                Selecting a run attaches it to your messages; click the x on its
                chip to detach it
              </li>
              <li>
                Generated workflows appear as artifacts with Apply and Copy
                buttons
              </li>
              <li>
                Generated job code appears as artifacts with Add and Copy
                buttons
              </li>
            </ul>

            <h4 className="font-semibold text-gray-900 pt-2">
              Using The Assistant Safely
            </h4>
            <p>
              The AI assistant uses Claude by Anthropic, a third-party AI model.
              Messages are stored on OpenFn servers and temporarily on Anthropic
              servers (up to 30 days) but are not used to train AI models.{' '}
              <a
                href="https://privacy.claude.com/en/collections/10672411-data-handling-retention"
                target="_blank"
                rel="noopener noreferrer"
                className="text-primary-600 hover:text-primary-700"
              >
                Read more about this here
              </a>
              .
            </p>
            <p>
              Although we continuously monitor and improve the model, the
              Assistant can sometimes provide incorrect or misleading responses.
              Always review and verify the output.
            </p>
            <p>
              Remember that all responses are generated by an algorithm. You are
              responsible for how its output is used.
            </p>
            <p>
              <strong>Important:</strong> Do not deploy auto-generated code in
              production without thorough testing. Do not include real user
              data, personally identifiable information, or sensitive business
              data in your queries.
            </p>

            <h4 className="font-semibold text-gray-900 pt-2">How it works</h4>
            <p>
              The Assistant uses{' '}
              <a
                href="https://www.anthropic.com/"
                target="_blank"
                rel="noopener noreferrer"
                className="text-primary-600 hover:text-primary-700"
              >
                Claude by Anthropic
              </a>
              , a large language model designed with a commitment to safety and
              privacy.
            </p>
            <p>
              <strong>What it reads:</strong> your workflow, every time. It
              needs the steps and their code to answer anything about them, and
              changes it makes are applied to the canvas as they arrive.
            </p>
            <p>
              <strong>What you attach:</strong> with a run selected, the latest
              part of its logs and the shape of each step's input and output go
              with your message until you detach it. Logs go as they were
              written, including any records they print. In the shape, the field
              names go as they are and the values are replaced by their types.
            </p>
            <p>
              All chat sessions are shared with project collaborators. Everyone
              with access to the workflow or job can see the conversation
              history.
            </p>
            <p>
              The Assistant combines hand-written prompts with information from{' '}
              <a
                href="https://docs.openfn.org"
                target="_blank"
                rel="noopener noreferrer"
                className="text-primary-600 hover:text-primary-700"
              >
                docs.openfn.org
              </a>{' '}
              to provide accurate, context-aware responses.
            </p>

            <h4 className="font-semibold text-gray-900 pt-2">Learn More</h4>
            <p>
              Read about our approach to AI in the{' '}
              <a
                href="https://www.openfn.org/ai"
                target="_blank"
                rel="noopener noreferrer"
                className="text-primary-600 hover:text-primary-700"
              >
                OpenFn Responsible AI Policy
              </a>
              .
            </p>
          </div>
        </div>
      )}

      {connectionState === 'connecting' && (
        <div className="absolute inset-0 z-50 bg-white flex items-center justify-center">
          <div className="flex items-center gap-2 text-gray-600">
            <span className="hero-arrow-path h-5 w-5 animate-spin" />
            <span className="text-sm">
              {sessionId ? 'Loading messages...' : 'Loading conversations...'}
            </span>
          </div>
        </div>
      )}

      <AlertDialog
        isOpen={showSwitchToDraftDialog}
        onClose={() => {
          setShowSwitchToDraftDialog(false);
        }}
        onConfirm={handleConfirmSwitchToDraft}
        title="Switch to draft"
        description="This takes the workflow out of production. Its triggers will be turned off and it will stop processing data until you go live again."
        confirmLabel="Switch to draft"
        variant="primary"
      />
    </aside>
  );
}
