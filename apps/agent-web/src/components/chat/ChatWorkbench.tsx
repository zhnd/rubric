"use client";

import { useCallback, useRef, useState } from "react";
import type { ContextAttachQuotePayload } from "@rubric/bridge-schema";
import { AgentHeader } from "./AgentHeader";
import { MessageList } from "./MessageList";
import { PromptComposer } from "./PromptComposer";
import { DEFAULT_QUOTE_PROMPTS } from "./chat-reducer";
import { useAgentChat } from "./use-agent-chat";
import { useBridgeSession } from "./use-bridge-session";

export function ChatWorkbench() {
  const textareaRef = useRef<HTMLTextAreaElement | null>(null);
  const [inputValue, setInputValue] = useState("");

  const handleQuoteAttached = useCallback(
    (quote: ContextAttachQuotePayload) => {
      const suggestedDraft = DEFAULT_QUOTE_PROMPTS[quote.mode];
      if (suggestedDraft.length > 0) {
        setInputValue((prev) =>
          prev.trim().length === 0 ? suggestedDraft : prev
        );
      }
      textareaRef.current?.focus();
    },
    []
  );

  const session = useBridgeSession({
    onQuoteAttached: handleQuoteAttached,
  });

  const chat = useAgentChat({
    bridge: session.bridge,
    isBridgeInitialized: session.isInitialized,
    bootstrapError: session.bootstrapError,
    activeAgentId: session.activeAgentId,
    docMeta: session.docMeta,
    contextId: session.contextId,
    onContextIdChange: session.setContextId,
  });

  const { sendPrompt } = chat;
  const { pendingQuote, setPendingQuote } = session;

  const handleSendPrompt = useCallback(
    (explicitPrompt?: string) => {
      const rawText = explicitPrompt ?? inputValue;
      const attachedQuote = pendingQuote;
      void sendPrompt(rawText, attachedQuote, () => {
        if (explicitPrompt === undefined) {
          setInputValue("");
        }
        setPendingQuote(null);
      });
    },
    [inputValue, pendingQuote, sendPrompt, setPendingQuote]
  );

  return (
    <main className="flex h-screen w-full flex-col overflow-hidden bg-transparent text-foreground">
      <AgentHeader
        agentCard={chat.agentCard}
        connectionState={chat.connectionState}
        connectionError={chat.connectionError}
        docMeta={session.docMeta}
        isNativeBridge={session.isNativeBridge}
        isStreaming={chat.isStreaming}
        hasMessages={chat.messages.length > 0}
        onJumpToPage={session.jumpToPage}
        onClearConversation={chat.clearConversation}
        onRefreshAgent={chat.refreshAgent}
      />

      <MessageList
        messages={chat.messages}
        docMeta={session.docMeta}
        isStreaming={chat.isStreaming}
        isReady={chat.connectionState === "ready"}
        onJumpToPage={session.jumpToPage}
        onJumpToQuote={session.jumpToQuote}
        onOpenExternalURL={session.openExternalURL}
        onPickSuggestion={(prompt) => {
          handleSendPrompt(prompt);
        }}
      />

      <PromptComposer
        value={inputValue}
        onChange={setInputValue}
        onSend={() => {
          void handleSendPrompt();
        }}
        onStop={chat.stopGeneration}
        isStreaming={chat.isStreaming}
        disabled={chat.connectionState !== "ready"}
        docMeta={session.docMeta}
        pendingQuote={session.pendingQuote}
        onDismissQuote={() => session.setPendingQuote(null)}
        onJumpToQuote={session.jumpToQuote}
        textareaRef={textareaRef}
      />
    </main>
  );
}
