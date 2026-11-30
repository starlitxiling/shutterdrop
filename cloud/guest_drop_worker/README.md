# ShutterDrop 5G 公网临时快传中转（可选自托管 Cloudflare Worker）

当你不想让路人连你的手机热点（纯走 5G 蜂窝网络、不加微信、扫二维码直接用浏览器保存原图，且到期自动销毁）时，可用免费版 Cloudflare Worker + KV 1 分钟部署自己的私有快传节点：

```bash
cd cloud/guest_drop_worker
npx wrangler kv namespace create DROPS_KV
# 将输出的 id 填入 wrangler.toml
npx wrangler deploy
```

部署完成后，将 Worker 地址（例如 `https://shutterdrop-guest-drop-relay.<your-subdomain>.workers.dev`）填入 ShutterDrop **「送图」->「5G 公网快传」** 中即可使用。

> 如仅使用「离线热点 / 局域网直传」模式，无需部署任何服务器。
