"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import {
  type ContextAttachQuotePayload,
  type DocumentMetadata,
  RUBRIC_LOCAL_AGENT_ID,
} from "@rubric/bridge-schema";
import { type RubricBridge, getRubricBridge } from "@/lib/bridge/rubric-bridge";
import { applyThemeToDocument } from "./theme-sync";

export interface UseBridgeSessionOptions {
  onQuoteAttached?: (quote: ContextAttachQuotePayload) => void;
}

export interface BridgeSession {
  bridge: RubricBridge | null;
  isInitialized: boolean;
  bootstrapError: string | null;
  isNativeBridge: boolean;
  activeAgentId: string;
  docMeta: DocumentMetadata | null;
  contextId: string | undefined;
  setContextId: (next: string | undefined) => void;
  pendingQuote: ContextAttachQuotePayload | null;
  setPendingQuote: (next: ContextAttachQuotePayload | null) => void;
  jumpToPage: (page: number) => void;
  jumpToQuote: (quote: ContextAttachQuotePayload) => void;
  openExternalURL: (url: string) => void;
}

export function useBridgeSession(
  options: UseBridgeSessionOptions = {}
): BridgeSession {
  const bridgeRef = useRef<RubricBridge | null>(null);
  const onQuoteAttachedRef = useRef(options.onQuoteAttached);

  const [bridge, setBridge] = useState<RubricBridge | null>(null);
  const [isInitialized, setIsInitialized] = useState(false);
  const [bootstrapError, setBootstrapError] = useState<string | null>(null);
  const [isNativeBridge, setIsNativeBridge] = useState(true);
  const [activeAgentId, setActiveAgentId] = useState<string>(
    RUBRIC_LOCAL_AGENT_ID
  );
  const [docMeta, setDocMeta] = useState<DocumentMetadata | null>(null);
  const [contextId, setContextId] = useState<string | undefined>(undefined);
  const [pendingQuote, setPendingQuote] =
    useState<ContextAttachQuotePayload | null>(null);

  useEffect(() => {
    onQuoteAttachedRef.current = options.onQuoteAttached;
  }, [options.onQuoteAttached]);

  useEffect(() => {
    const activeBridge = getRubricBridge();
    bridgeRef.current = activeBridge;
    let disposed = false;

    const unsubscribeTheme = activeBridge.subscribe("theme.changed", (theme) => {
      applyThemeToDocument(theme);
    });

    const unsubscribeDocument = activeBridge.subscribe(
      "document.changed",
      (nextDoc) => {
        setDocMeta(nextDoc);
        if (nextDoc?.a2aContextId) {
          setContextId(nextDoc.a2aContextId);
        }
      }
    );

    const unsubscribeQuote = activeBridge.subscribe(
      "context.attachQuote",
      (quote) => {
        setPendingQuote(quote);
        onQuoteAttachedRef.current?.(quote);
      }
    );

    void (async () => {
      try {
        const initial = await activeBridge.invoke("app.getInitialState", {});
        if (disposed) {
          return;
        }
        setBridge(activeBridge);
        setIsNativeBridge(activeBridge.isNative);
        applyThemeToDocument({
          colorScheme: initial.colorScheme,
          accentHex: initial.accentHex,
        });
        setActiveAgentId(initial.activeAgentId);
        setDocMeta(initial.docMeta);
        if (initial.docMeta?.a2aContextId) {
          setContextId(initial.docMeta.a2aContextId);
        }
        setBootstrapError(null);
        setIsInitialized(true);
      } catch (error) {
        if (!disposed) {
          setBridge(activeBridge);
          setBootstrapError(
            error instanceof Error
              ? error.message
              : "Bridge initialization failed"
          );
          setIsInitialized(true);
        }
      }
    })();

    return () => {
      disposed = true;
      unsubscribeTheme();
      unsubscribeDocument();
      unsubscribeQuote();
    };
  }, []);

  const jumpToPage = useCallback((page: number) => {
    const activeBridge = bridgeRef.current;
    if (!activeBridge) {
      return;
    }
    void activeBridge
      .invoke("pdf.jumpTo", { page, flash: true })
      .catch((error) => {
        console.error("[useBridgeSession] pdf.jumpTo failed:", error);
      });
  }, []);

  const jumpToQuote = useCallback((quote: ContextAttachQuotePayload) => {
    const activeBridge = bridgeRef.current;
    if (!activeBridge) {
      return;
    }
    void activeBridge
      .invoke("pdf.jumpTo", {
        page: quote.page,
        rects: quote.rects,
        flash: true,
      })
      .catch((error) => {
        console.error("[useBridgeSession] pdf.jumpTo quote failed:", error);
      });
  }, []);

  const openExternalURL = useCallback((url: string) => {
    const activeBridge = bridgeRef.current;
    if (!activeBridge) {
      return;
    }
    void activeBridge
      .invoke("app.openExternalURL", { url })
      .catch((error) => {
        console.error("[useBridgeSession] openExternalURL failed:", error);
      });
  }, []);

  return {
    bridge,
    isInitialized,
    bootstrapError,
    isNativeBridge,
    activeAgentId,
    docMeta,
    contextId,
    setContextId,
    pendingQuote,
    setPendingQuote,
    jumpToPage,
    jumpToQuote,
    openExternalURL,
  };
}
