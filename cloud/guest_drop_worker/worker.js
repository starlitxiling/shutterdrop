/**
 * ShutterDrop 5G Ephemeral Guest Drop Relay Worker (Cloudflare Workers + KV)
 *
 * Endpoints:
 *   POST   /api/drops            -> creates a TTL-expiring photo drop, returns { token, shareUrl, expiresAt }
 *   GET    /drop/:token          -> mobile-first H5 pickup gallery page
 *   GET    /drop/:token/file/:id -> downloads full-res filtered/watermarked image bytes
 *   DELETE /api/drops/:token     -> immediately deletes drop early
 */

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, DELETE, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type",
};

function randomToken(len = 8) {
  const chars = "abcdefghjkmnpqrstuvwxyz23456789";
  const buf = new Uint8Array(len);
  crypto.getRandomValues(buf);
  return Array.from(buf, (b) => chars[b % chars.length]).join("");
}

function escHtml(v = "") {
  return String(v)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function base64ToUint8Array(b64) {
  const bin = atob(b64);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) {
    bytes[i] = bin.charCodeAt(i);
  }
  return bytes;
}

export default {
  async fetch(request, env) {
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }

    const url = new URL(request.url);
    const parts = url.pathname.split("/").filter(Boolean);

    // POST /api/drops
    if (request.method === "POST" && parts[0] === "api" && parts[1] === "drops" && parts.length === 2) {
      const payload = await request.json();
      const ttlSeconds = Math.max(60, Math.min(Number(payload.ttlSeconds || 900), 86400));
      const token = randomToken(8);
      const expiresAt = new Date(Date.now() + ttlSeconds * 1000).toISOString();

      await env.DROPS_KV.put(
        `drop:${token}`,
        JSON.stringify({
          expiresAt,
          photographerCard: payload.photographerCard || { enabled: false },
          photos: payload.photos || [],
        }),
        { expirationTtl: ttlSeconds }
      );

      return Response.json(
        {
          token,
          shareUrl: `${url.origin}/drop/${token}`,
          expiresAt,
        },
        { headers: CORS_HEADERS }
      );
    }

    // DELETE /api/drops/:token
    if (request.method === "DELETE" && parts[0] === "api" && parts[1] === "drops" && parts.length === 3) {
      await env.DROPS_KV.delete(`drop:${parts[2]}`);
      return Response.json({ deleted: true }, { headers: CORS_HEADERS });
    }

    // GET /drop/:token/file/:id
    if (request.method === "GET" && parts[0] === "drop" && parts[2] === "file" && parts.length === 4) {
      const raw = await env.DROPS_KV.get(`drop:${parts[1]}`);
      if (!raw) return new Response("Not Found", { status: 404 });
      const data = JSON.parse(raw);
      const photo = (data.photos || []).find((p) => p.id === parts[3]);
      if (!photo) return new Response("Not Found", { status: 404 });

      const headers = new Headers({
        "Content-Type": photo.mimeType || "image/png",
        "Cache-Control": "no-store, max-age=0",
      });
      if (url.searchParams.get("dl") === "1") {
        headers.set(
          "Content-Disposition",
          `attachment; filename*=UTF-8''${encodeURIComponent(photo.filename || "photo.png")}`
        );
      }
      return new Response(base64ToUint8Array(photo.dataBase64), { headers });
    }

    // GET /drop/:token
    if (request.method === "GET" && parts[0] === "drop" && parts.length === 2) {
      const token = parts[1];
      const raw = await env.DROPS_KV.get(`drop:${token}`);
      if (!raw) {
        return new Response("<h3>取图链接已过期或已被摄影师销毁</h3>", {
          status: 410,
          headers: { "Content-Type": "text/html; charset=utf-8" },
        });
      }
      const data = JSON.parse(raw);
      const photos = data.photos || [];
      const card = data.photographerCard || {};
      const cardsHtml = photos
        .map((p) => {
          const fileUrl = `/drop/${encodeURIComponent(token)}/file/${encodeURIComponent(p.id)}`;
          return `<article style="background:#161a21;border:1px solid #2a313f;border-radius:16px;overflow:hidden;margin-bottom:14px;">
            <img src="${fileUrl}" alt="${escHtml(p.filename)}" style="width:100%;display:block;max-height:70vh;object-fit:contain;background:#090b0f;" />
            <div style="padding:12px 14px;">
              <div style="font-weight:700;margin-bottom:8px;">${escHtml(p.filename)}</div>
              <a href="${fileUrl}?dl=1" download="${escHtml(p.filename)}" style="display:block;text-align:center;text-decoration:none;background:#ff6b35;color:#fff;font-weight:700;padding:11px;border-radius:12px;">保存原图到手机</a>
            </div>
          </article>`;
        })
        .join("\n");

      const creatorHtml =
        card.enabled && (card.displayName || card.handle)
          ? `<section style="background:#161a21;border:1px solid #2a313f;border-radius:16px;padding:14px;">
              <div style="font-size:11px;color:#ff6b35;font-weight:700;">摄影师名片 · ${escHtml(card.platform || "")}</div>
              <div style="font-size:16px;font-weight:700;margin-top:4px;">${escHtml(card.displayName || "")}</div>
              <div style="margin-top:6px;color:#cbd5e1;">${escHtml(card.handle || "")}</div>
            </section>`
          : "";

      const html = `<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>ShutterDrop 5G 快传</title></head>
        <body style="margin:0;background:#0d0f13;color:#f4f6fa;font-family:-apple-system,BlinkMacSystemFont,sans-serif;padding:16px;">
          <div style="max-width:560px;margin:0 auto;">
            <div style="background:#161a21;border:1px solid #2a313f;border-radius:16px;padding:14px;margin-bottom:14px;">
              <strong>ShutterDrop 现场送图 · 共 ${photos.length} 张</strong>
              <p style="font-size:12px;color:#98a2b3;margin:6px 0 0;">阅后即焚临时链接，点击保存高清成片到手机相册。</p>
            </div>
            ${cardsHtml}
            ${creatorHtml}
          </div>
        </body></html>`;
      return new Response(html, {
        headers: {
          "Content-Type": "text/html; charset=utf-8",
          "Cache-Control": "no-store, max-age=0",
        },
      });
    }

    return new Response("ShutterDrop Guest Drop Relay Ready", { status: 200 });
  },
};
