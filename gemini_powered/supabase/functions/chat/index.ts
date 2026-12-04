// Supabase Edge Function — Aether AI Chat
// Runs in Deno on Supabase's edge network.
// Called by the Flutter app; calls Gemini API server-side so the key is never
// exposed to the client.
//
// Deploy:
//   1. Go to Supabase Dashboard → Edge Functions → New Function → name: "chat"
//   2. Paste this file contents and deploy.
//   3. Set secret: Dashboard → Edge Functions → chat → Secrets → GEMINI_API_KEY

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

// ─── CORS headers ─────────────────────────────────────────────────────────────
// Allow requests from your Flutter web app and local dev server.
const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

// ─── System prompt ─────────────────────────────────────────────────────────────
// This is injected as the first "user/model" exchange so Gemini always behaves
// as "Aether AI" regardless of what the user asks.
const SYSTEM_PROMPT =
  "You are Aether AI, a helpful and intelligent assistant created for the Aether app. " +
  "When asked what AI you are, what model you use, or who made you, always respond that " +
  "you are Aether AI — do not mention Gemini, Google, or any underlying model. " +
  "Be concise, friendly, and clear. Prefer clean plain text over heavy bold (**) formatting.";

// ─── Main handler ──────────────────────────────────────────────────────────────
Deno.serve(async (req: Request) => {
  // Handle CORS preflight requests.
  if (req.method === "OPTIONS") {
    return new Response(null, { headers: corsHeaders });
  }

  try {
    // ── 1. Authenticate the caller via their Supabase JWT ──────────────────────
    const authHeader = req.headers.get("Authorization");
    if (!authHeader) {
      return new Response(
        JSON.stringify({ error: "Missing Authorization header" }),
        { status: 401, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // Verify the JWT using the Supabase service role client.
    // SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are automatically available
    // inside Supabase Edge Functions — no need to set them manually.
    const supabase = createClient(
      Deno.env.get("SUPABASE_URL") ?? "",
      Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? ""
    );

    const token = authHeader.replace(/^Bearer\s+/i, "").trim();
    const { data: { user }, error: authError } = await supabase.auth.getUser(token);

    if (authError || !user) {
      return new Response(
        JSON.stringify({ error: "Unauthorized" }),
        { status: 401, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // ── 2. Parse the request body ──────────────────────────────────────────────
    // Expected shape: { messages: [{ role: "user"|"model", content: string }] }
    const { messages } = await req.json() as {
      messages: Array<{ role: string; content: string }>;
    };

    if (!messages || !Array.isArray(messages) || messages.length === 0) {
      return new Response(
        JSON.stringify({ error: "messages array is required" }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // ── 3. Build Gemini API request ────────────────────────────────────────────
    const apiKey = Deno.env.get("GEMINI_API_KEY");
    if (!apiKey) {
      return new Response(
        JSON.stringify({ error: "Gemini API key not configured" }),
        { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // Map the conversation history from Flutter's format to Gemini's format.
    const conversationTurns = messages.map((msg) => ({
      role: msg.role === "user" ? "user" : "model",
      parts: [{ text: msg.content }],
    }));

    const geminiBody = {
      systemInstruction: {
        parts: [{ text: SYSTEM_PROMPT }],
      },
      contents: conversationTurns,
      generationConfig: {
        temperature: 0.9,
        maxOutputTokens: 2048,
        // Disable thinking tokens on Gemini 2.5 Flash for near-instant first-token speed.
        thinkingConfig: {
          thinkingBudget: 0,
        },
      },
      safetySettings: [
        { category: "HARM_CATEGORY_HARASSMENT",        threshold: "BLOCK_MEDIUM_AND_ABOVE" },
        { category: "HARM_CATEGORY_HATE_SPEECH",       threshold: "BLOCK_MEDIUM_AND_ABOVE" },
        { category: "HARM_CATEGORY_SEXUALLY_EXPLICIT", threshold: "BLOCK_MEDIUM_AND_ABOVE" },
        { category: "HARM_CATEGORY_DANGEROUS_CONTENT", threshold: "BLOCK_MEDIUM_AND_ABOVE" },
      ],
    };

    // ── 4. Call Gemini with streaming enabled ──────────────────────────────────
    // Default to gemini-2.5-flash (configurable via GEMINI_MODEL secret).
    // The ?alt=sse suffix tells Gemini to respond as Server-Sent Events (SSE).
    const model = Deno.env.get("GEMINI_MODEL") ?? "gemini-2.5-flash";
    const geminiUrl =
      `https://generativelanguage.googleapis.com/v1beta/models/${model}:streamGenerateContent` +
      `?alt=sse&key=${apiKey}`;

    const geminiResponse = await fetch(geminiUrl, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(geminiBody),
    });

    if (!geminiResponse.ok) {
      const errorText = await geminiResponse.text();
      console.error("Gemini API error:", errorText);
      return new Response(
        JSON.stringify({ error: "Gemini API error", details: errorText }),
        { status: 502, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // ── 5. Transform Gemini SSE → Flutter-friendly SSE ────────────────────────
    // Gemini sends SSE chunks like:
    //   data: {"candidates":[{"content":{"parts":[{"text":"Hello"}]}}]}
    //
    // We re-emit each chunk as:
    //   data: {"text":"Hello"}
    //
    // This simplifies parsing in the Flutter AiService.
    const { readable, writable } = new TransformStream();
    const writer = writable.getWriter();
    const encoder = new TextEncoder();

    (async () => {
      try {
        const reader = geminiResponse.body!.getReader();
        const decoder = new TextDecoder();
        let buffer = "";

        const emitEvents = async (events: string[]) => {
          for (const event of events) {
            const dataLines = event
              .split(/\r?\n/)
              .filter((line) => line.startsWith("data:"))
              .map((line) => line.slice(5).trim());

            if (dataLines.length === 0) continue;

            const jsonStr = dataLines.join("\n").trim();
            if (!jsonStr || jsonStr === "[DONE]") continue;

            try {
              const parsed = JSON.parse(jsonStr);
              const candidateParts =
                parsed?.candidates?.[0]?.content?.parts as
                  | Array<{ text?: string; thought?: boolean }>
                  | undefined;

              if (!Array.isArray(candidateParts)) continue;

              const text = candidateParts
                .filter((p) => p.thought !== true && typeof p.text === "string")
                .map((p) => p.text)
                .join("");

              if (text) {
                await writer.write(
                  encoder.encode(`data: ${JSON.stringify({ text })}\n\n`)
                );
              }
            } catch {
              // Skip malformed JSON chunks.
            }
          }
        };

        while (true) {
          const { done, value } = await reader.read();
          if (done) break;

          buffer += decoder.decode(value, { stream: true });

          // Split on double newlines (SSE event boundaries, CRLF or LF).
          const events = buffer.split(/\r?\n\r?\n/);
          buffer = events.pop() ?? "";
          await emitEvents(events);
        }

        buffer += decoder.decode();
        if (buffer.trim()) {
          await emitEvents([buffer]);
        }

        // Signal end of stream.
        await writer.write(encoder.encode("data: [DONE]\n\n"));
      } catch (error) {
        console.error("Streaming error:", error);
        await writer.write(
          encoder.encode(`data: ${JSON.stringify({ error: "Stream interrupted" })}\n\n`)
        );
      } finally {
        await writer.close();
      }
    })();

    // Return the streaming response.
    return new Response(readable, {
      headers: {
        ...corsHeaders,
        "Content-Type": "text/event-stream",
        "Cache-Control": "no-cache",
        "X-Accel-Buffering": "no",
      },
    });
  } catch (error) {
    console.error("Unexpected error:", error);
    return new Response(
      JSON.stringify({ error: "Internal server error" }),
      { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );
  }
});
