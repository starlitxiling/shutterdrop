import 'dart:convert';
import 'dart:typed_data';

enum GuestDropMode {
  lanHotspot('离线热点/局域网直传', '零流量 · 路人扫码即刻下原图'),
  cloudRelay('5G 公网临时快传', '免连热点 · 扫码直接阅后即焚取图');

  const GuestDropMode(this.label, this.subtitle);

  final String label;
  final String subtitle;
}

/// Optional social portfolio badge shown on the guest pickup page (never WeChat).
class PhotographerCard {
  const PhotographerCard({
    this.enabled = false,
    this.displayName = '',
    this.platform = '小红书',
    this.handle = '',
    this.bio = '',
  });

  final bool enabled;
  final String displayName;
  final String platform;
  final String handle;
  final String bio;

  bool get hasVisibleContent =>
      enabled &&
      (displayName.trim().isNotEmpty || handle.trim().isNotEmpty);

  PhotographerCard copyWith({
    bool? enabled,
    String? displayName,
    String? platform,
    String? handle,
    String? bio,
  }) {
    return PhotographerCard(
      enabled: enabled ?? this.enabled,
      displayName: displayName ?? this.displayName,
      platform: platform ?? this.platform,
      handle: handle ?? this.handle,
      bio: bio ?? this.bio,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'enabled': enabled,
        'displayName': displayName,
        'platform': platform,
        'handle': handle,
        'bio': bio,
      };

  factory PhotographerCard.fromJson(Map<String, Object?> map) {
    return PhotographerCard(
      enabled: map['enabled'] == true,
      displayName: map['displayName']?.toString() ?? '',
      platform: map['platform']?.toString() ?? '小红书',
      handle: map['handle']?.toString() ?? '',
      bio: map['bio']?.toString() ?? '',
    );
  }
}

class GuestDropPhoto {
  GuestDropPhoto({
    required this.id,
    required this.filename,
    required this.mimeType,
    required this.bytes,
    this.cameraModel,
    this.exposureSummary,
    this.filterName,
    this.downloadCount = 0,
  });

  final String id;
  final String filename;
  final String mimeType;
  final Uint8List bytes;
  final String? cameraModel;
  final String? exposureSummary;
  final String? filterName;
  int downloadCount;

  String get formattedSize {
    if (bytes.length < 1024 * 1024) {
      return '${(bytes.length / 1024).toStringAsFixed(0)} KB';
    }
    return '${(bytes.length / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}

/// Zero-CDN mobile-first HTML5 pickup gallery served to strangers scanning the QR.
abstract final class GuestDropHtmlBuilder {
  static String buildPickupPageHtml({
    required String token,
    required List<GuestDropPhoto> photos,
    required DateTime expiresAt,
    required PhotographerCard photographerCard,
    bool embeddedPreviewDataUri = false,
  }) {
    final safeToken = Uri.encodeComponent(token);
    final expiryText = _formatExpiry(expiresAt);

    final cardsBuffer = StringBuffer();
    for (final p in photos) {
      final safeId = Uri.encodeComponent(p.id);
      final fileUrl = '/drop/$safeToken/file/$safeId';
      final src = embeddedPreviewDataUri
          ? 'data:${p.mimeType};base64,${base64Encode(p.bytes)}'
          : fileUrl;
      final dlHref = embeddedPreviewDataUri ? src : '$fileUrl?dl=1';

      cardsBuffer.writeln('''
      <article class="card">
        <div class="thumb-wrap">
          <img src="$src" alt="${_esc(p.filename)}" loading="lazy" />
        </div>
        <div class="meta">
          <div class="row-top">
            <span class="fname">${_esc(p.filename)}</span>
            <span class="fsize">${_esc(p.formattedSize)}</span>
          </div>
          <div class="badges">
            ${p.cameraModel != null && p.cameraModel!.isNotEmpty ? '<span class="badge">${_esc(p.cameraModel!)}</span>' : ''}
            ${p.exposureSummary != null && p.exposureSummary!.isNotEmpty ? '<span class="badge">${_esc(p.exposureSummary!)}</span>' : ''}
            ${p.filterName != null && p.filterName!.isNotEmpty ? '<span class="badge accent">${_esc(p.filterName!)}</span>' : ''}
          </div>
          <a class="dl-btn" href="$dlHref" download="${_esc(p.filename)}">保存原图到手机</a>
        </div>
      </article>''');
    }

    final creatorHtml = photographerCard.hasVisibleContent
        ? '''
    <section class="creator">
      <div class="creator-title">摄影师名片 · ${_esc(photographerCard.platform)}</div>
      <div class="creator-name">${_esc(photographerCard.displayName.isEmpty ? 'ShutterDrop 摄影师' : photographerCard.displayName)}</div>
      ${photographerCard.handle.trim().isNotEmpty ? '<div class="creator-handle"><code id="creator-handle">${_esc(photographerCard.handle.trim())}</code><button type="button" onclick="copyHandle()">复制主页号</button></div>' : ''}
      ${photographerCard.bio.trim().isNotEmpty ? '<p class="creator-bio">${_esc(photographerCard.bio.trim())}</p>' : ''}
    </section>'''
        : '';

    return '''<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover" />
  <title>ShutterDrop 现场取图</title>
  <style>
    :root { color-scheme: dark; }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Helvetica Neue", sans-serif;
      background: #0d0f13;
      color: #f4f6fa;
      padding: 18px 14px 36px;
    }
    .wrap { max-width: 560px; margin: 0 auto; }
    header {
      background: #161a21;
      border: 1px solid #2a313f;
      border-radius: 16px;
      padding: 16px;
      margin-bottom: 14px;
    }
    .brand {
      display: flex;
      align-items: center;
      justify-content: space-between;
      font-weight: 800;
      font-size: 17px;
    }
    .brand span.pill {
      font-size: 11px;
      font-weight: 700;
      color: #2dd4bf;
      background: rgba(45, 212, 191, 0.14);
      border: 1px solid rgba(45, 212, 191, 0.45);
      padding: 3px 9px;
      border-radius: 999px;
    }
    .sub {
      margin: 8px 0 0;
      font-size: 13px;
      line-height: 1.5;
      color: #98a2b3;
    }
    .card {
      background: #161a21;
      border: 1px solid #2a313f;
      border-radius: 16px;
      overflow: hidden;
      margin-bottom: 14px;
    }
    .thumb-wrap { background: #090b0f; text-align: center; }
    .thumb-wrap img {
      display: block;
      width: 100%;
      max-height: 70vh;
      object-fit: contain;
    }
    .meta { padding: 12px 14px 14px; }
    .row-top {
      display: flex;
      justify-content: space-between;
      align-items: baseline;
      gap: 8px;
      margin-bottom: 8px;
    }
    .fname { font-weight: 700; font-size: 14px; word-break: break-all; }
    .fsize { font-size: 12px; color: #98a2b3; white-space: nowrap; }
    .badges { display: flex; flex-wrap: wrap; gap: 6px; margin-bottom: 12px; }
    .badge {
      font-size: 11px;
      padding: 3px 8px;
      border-radius: 8px;
      background: #1e242e;
      border: 1px solid #2a313f;
      color: #e2e8f0;
    }
    .badge.accent {
      color: #ff6b35;
      background: rgba(255, 107, 53, 0.14);
      border-color: rgba(255, 107, 53, 0.45);
    }
    .dl-btn {
      display: block;
      width: 100%;
      text-align: center;
      text-decoration: none;
      background: #ff6b35;
      color: #ffffff;
      font-weight: 700;
      font-size: 14px;
      padding: 11px 14px;
      border-radius: 12px;
    }
    .creator {
      background: #161a21;
      border: 1px solid #2a313f;
      border-radius: 16px;
      padding: 14px;
      margin-top: 6px;
    }
    .creator-title { font-size: 11px; color: #ff6b35; font-weight: 700; }
    .creator-name { font-size: 16px; font-weight: 700; margin-top: 4px; }
    .creator-handle {
      display: flex;
      align-items: center;
      gap: 8px;
      margin-top: 8px;
    }
    .creator-handle code {
      background: #1e242e;
      padding: 5px 9px;
      border-radius: 8px;
      font-size: 13px;
    }
    .creator-handle button {
      border: 1px solid #2a313f;
      background: #1e242e;
      color: #f4f6fa;
      padding: 5px 10px;
      border-radius: 8px;
      font-size: 12px;
      cursor: pointer;
    }
    .creator-bio { margin: 8px 0 0; font-size: 13px; color: #98a2b3; }
    footer {
      text-align: center;
      color: #64748b;
      font-size: 11px;
      margin-top: 14px;
    }
  </style>
</head>
<body>
  <div class="wrap">
    <header>
      <div class="brand">
        <span>ShutterDrop 现场送图</span>
        <span class="pill">共 ${photos.length} 张 · 无需加好友</span>
      </div>
      <p class="sub">
        点击下方按钮保存无压缩原图；iPhone Safari 也可长按图片选择「存储到“照片”」。链接将于 ${_esc(expiryText)} 自动失效。
      </p>
    </header>
    $cardsBuffer
    $creatorHtml
    <footer>Powered by ShutterDrop · Direct Photo Drop</footer>
  </div>
  <script>
    function copyHandle() {
      var el = document.getElementById('creator-handle');
      if (!el) return;
      if (navigator.clipboard) {
        navigator.clipboard.writeText(el.innerText);
      }
    }
  </script>
</body>
</html>''';
  }

  static String _formatExpiry(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  static String _esc(String value) {
    return value
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&#39;');
  }
}
