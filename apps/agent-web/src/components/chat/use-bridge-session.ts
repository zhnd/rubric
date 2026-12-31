"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import {
  type ContextAttachQuotePayload,
  type DocumentMetadata,
  RUBRIC_LOCAL_AGENT_ID,
} from "@rubric/bridge-schema";
import { type RubricBridge, getRubricBridge } from "@/lib/bridge/rubric-bridge";
import { reconcileDocumentChange } from "./session-transitions";
import { applyThemeToDocument } from "./theme-sync";

export interface UseBridgeSessionOptions {
  bridge?: RubricBridge;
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
  const prevDocIdRef = useRef<string | null>(null);
  const contextIdRef = useRef<string | undefined>(undefined);
  const pendingQuoteRef = useRef<ContextAttachQuotePayload | null>(null);

  const [bridge, setBridge] = useState<RubricBridge | null>(null);
  const [isInitialized, setIsInitialized] = useState(false);
  const [bootstrapError, setBootstrapError] = useState<string | null>(null);
  const [isNativeBridge, setIsNativeBridge] = useState(true);
  const [activeAgentId, setActiveAgentId] = useState<string>(
    RUBRIC_LOCAL_AGENT_ID
  );
  const [docMeta, setDocMeta] = useState<DocumentMetadata | null>(null);
  const [contextId, setContextIdState] = useState<string | undefined>(
    undefined
  );
  const [pendingQuote, setPendingQuoteState] =
    useState<ContextAttachQuotePayload | null>(null);

  const setContextId = useCallback((next: string | undefined) => {
    contextIdRef.current = next;
    setContextIdState(next);
  }, []);

  const setPendingQuote = useCallback(
    (next: ContextAttachQuotePayload | null) => {
      pendingQuoteRef.current = next;
      setPendingQuoteState(next);
    },
    []
  );

  useEffect(() => {
    onQuoteAttachedRef.current = options.onQuoteAttached;
  }, [options.onQuoteAttached]);

  const injectedBridge = options.bridge;

  useEffect(() => {
    const activeBridge = injectedBridge ?? getRubricBridge();
    bridgeRef.current = activeBridge;
    let disposed = false;

    const unsubscribeTheme = activeBridge.subscribe("theme.changed", (theme) => {
      applyThemeToDocument(theme);
    });

    const unsubscribeDocument = activeBridge.subscribe(
      "document.changed",
      (nextDoc) => {
        const reconciled = reconcileDocumentChange(
          prevDocIdRef.current,
          contextIdRef.current,
          pendingQuoteRef.current,
          nextDoc
        );
        prevDocIdRef.current = reconciled.nextDocId;
        setDocMeta(nextDoc);
        if (reconciled.nextContextId !== contextIdRef.current) {
          setContextId(reconciled.nextContextId);
        }
        if (reconciled.nextPendingQuote !== pendingQuoteRef.current) {
          setPendingQuote(reconciled.nextPendingQuote);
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
        const reconciled = reconcileDocumentChange(
          prevDocIdRef.current,
          contextIdRef.current,
          pendingQuoteRef.current,
          initial.docMeta
        );
        prevDocIdRef.current = reconciled.nextDocId;
        setDocMeta(initial.docMeta);
        setContextId(reconciled.nextContextId);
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
  }, [injectedBridge, setContextId, setPendingQuote]);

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
