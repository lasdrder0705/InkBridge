import CoreGraphics
import Foundation

// MARK: - Bridge 通信载荷模型

/// 与主文档共同可见的局部滚动区。矩形使用文档 CSS 坐标，滚动量只作用于该区内的批注。
public struct HTMLBridgeScrollRegion: Codable, Hashable, Sendable {
    public var containerId: String
    public var containerRect: CGRect
    public var scrollX: Double
    public var scrollY: Double
    /// 容器在 DOM 中明确处于隐藏状态（如切换页签/折叠收起导致 `display:none` 或尺寸归零）。
    public var isHidden: Bool

    public init(
        containerId: String,
        containerRect: CGRect,
        scrollX: Double = 0,
        scrollY: Double = 0,
        isHidden: Bool = false
    ) {
        self.containerId = containerId
        self.containerRect = containerRect
        self.scrollX = scrollX
        self.scrollY = scrollY
        self.isHidden = isHidden
    }

    private enum CodingKeys: String, CodingKey {
        case containerId, containerRect, scrollX, scrollY, isHidden
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rect = try c.decode(HTMLBridgeViewportState.RectPayload.self, forKey: .containerRect)
        containerId = try c.decode(String.self, forKey: .containerId)
        containerRect = CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
        scrollX = try c.decodeIfPresent(Double.self, forKey: .scrollX) ?? 0
        scrollY = try c.decodeIfPresent(Double.self, forKey: .scrollY) ?? 0
        isHidden = try c.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(containerId, forKey: .containerId)
        try c.encode(HTMLBridgeViewportState.RectPayload(
            x: containerRect.origin.x, y: containerRect.origin.y,
            width: containerRect.width, height: containerRect.height
        ), forKey: .containerRect)
        try c.encode(scrollX, forKey: .scrollX)
        try c.encode(scrollY, forKey: .scrollY)
        if isHidden {
            try c.encode(isHidden, forKey: .isHidden)
        }
    }
}

/// HTML 注入脚本上报的视口与活跃滚动容器状态。
public struct HTMLBridgeViewportState: Codable, Hashable, Sendable {
    public var scrollX: Double
    public var scrollY: Double
    public var containerId: String
    public var containerRect: CGRect
    public var contentWidth: Double
    public var contentHeight: Double
    public var zoom: Double
    public var isDocumentScroll: Bool
    public var viewportWidth: Double
    public var viewportHeight: Double
    public var scrollRegions: [HTMLBridgeScrollRegion]

    public init(
        scrollX: Double = 0,
        scrollY: Double = 0,
        containerId: String = "document",
        containerRect: CGRect = .zero,
        contentWidth: Double = 0,
        contentHeight: Double = 0,
        zoom: Double = 1.0,
        isDocumentScroll: Bool = true,
        viewportWidth: Double = 0,
        viewportHeight: Double = 0,
        scrollRegions: [HTMLBridgeScrollRegion] = []
    ) {
        self.scrollX = scrollX
        self.scrollY = scrollY
        self.containerId = containerId
        self.containerRect = containerRect
        self.contentWidth = contentWidth
        self.contentHeight = contentHeight
        self.zoom = zoom > 0 ? zoom : 1.0
        self.isDocumentScroll = isDocumentScroll
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
        self.scrollRegions = scrollRegions
    }

    private enum CodingKeys: String, CodingKey {
        case scrollX, scrollY, containerId, containerRect
        case contentWidth, contentHeight, zoom
        case isDocumentScroll, viewportWidth, viewportHeight, scrollRegions
    }

    fileprivate struct RectPayload: Codable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scrollX = try c.decodeIfPresent(Double.self, forKey: .scrollX) ?? 0
        scrollY = try c.decodeIfPresent(Double.self, forKey: .scrollY) ?? 0
        containerId = try c.decodeIfPresent(String.self, forKey: .containerId) ?? "document"
        if let rect = try c.decodeIfPresent(RectPayload.self, forKey: .containerRect) {
            containerRect = CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
        } else {
            containerRect = .zero
        }
        contentWidth = try c.decodeIfPresent(Double.self, forKey: .contentWidth) ?? 0
        contentHeight = try c.decodeIfPresent(Double.self, forKey: .contentHeight) ?? 0
        let rawZoom = try c.decodeIfPresent(Double.self, forKey: .zoom) ?? 1.0
        zoom = rawZoom > 0 ? rawZoom : 1.0
        isDocumentScroll = try c.decodeIfPresent(Bool.self, forKey: .isDocumentScroll) ?? (containerId == "document")
        viewportWidth = try c.decodeIfPresent(Double.self, forKey: .viewportWidth) ?? containerRect.width
        viewportHeight = try c.decodeIfPresent(Double.self, forKey: .viewportHeight) ?? containerRect.height
        scrollRegions = try c.decodeIfPresent([HTMLBridgeScrollRegion].self, forKey: .scrollRegions) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(scrollX, forKey: .scrollX)
        try c.encode(scrollY, forKey: .scrollY)
        try c.encode(containerId, forKey: .containerId)
        try c.encode(
            RectPayload(
                x: containerRect.origin.x,
                y: containerRect.origin.y,
                width: containerRect.size.width,
                height: containerRect.size.height
            ),
            forKey: .containerRect
        )
        try c.encode(contentWidth, forKey: .contentWidth)
        try c.encode(contentHeight, forKey: .contentHeight)
        try c.encode(zoom, forKey: .zoom)
        try c.encode(isDocumentScroll, forKey: .isDocumentScroll)
        try c.encode(viewportWidth, forKey: .viewportWidth)
        try c.encode(viewportHeight, forKey: .viewportHeight)
        if !scrollRegions.isEmpty { try c.encode(scrollRegions, forKey: .scrollRegions) }
    }
}

/// 场景身份识别来源。
public enum HTMLSceneKeySource: String, Codable, Hashable, Sendable {
    case modal
    case explicit
    case slide
    case hash
    case activeNavigation
    case visibleHeading
    case fallback
}

/// 页面中数学公式与交互控件的只读探测摘要。
public struct HTMLBridgeFeatureSummary: Codable, Hashable, Sendable {
    public var hasMath: Bool
    public var mathCount: Int
    public var interactiveCount: Int
    public var hasInternalScrollContainer: Bool

    public init(
        hasMath: Bool = false,
        mathCount: Int = 0,
        interactiveCount: Int = 0,
        hasInternalScrollContainer: Bool = false
    ) {
        self.hasMath = hasMath
        self.mathCount = mathCount
        self.interactiveCount = interactiveCount
        self.hasInternalScrollContainer = hasInternalScrollContainer
    }
}

/// `HTMLBridgeMessage.EventType` 的公开类型别名，便于跨模块引用消息事件类型。
public typealias HTMLBridgeMessageType = HTMLBridgeMessage.EventType

/// 从 `InkHTMLBridge.js` 推送至原生 `WKWebView` 或宿主 `iframe` 的标准消息载荷。
public struct HTMLBridgeMessage: Codable, Hashable, Sendable {
    public enum EventType: String, Codable, Hashable, Sendable {
        case ready
        case scroll
        case sceneChange
        case resize
        case fullscreenChange
    }

    public var type: EventType
    public var sceneKey: String
    public var sceneTitle: String
    public var sceneSource: HTMLSceneKeySource
    /// 原始未编码的章节标识（例如 `window.InkBridge.currentSceneId` 或去掉前导 `#` 后的 URL hash）。
    public var rawSceneId: String?
    /// 旧版归一化规则推导出的兼容键（例如 `explicit:q-1` / `hash:q-1`），用于历史笔记安全迁移。
    public var legacySceneKey: String?
    public var viewport: HTMLBridgeViewportState
    public var features: HTMLBridgeFeatureSummary?
    /// 当 `type == .fullscreenChange` 时携带网页请求的目标全屏态；其他事件默认 `nil`。
    public var isFullscreen: Bool?
    public var timestampMs: Double

    public init(
        type: EventType,
        sceneKey: String = "",
        sceneTitle: String = "",
        sceneSource: HTMLSceneKeySource = .fallback,
        rawSceneId: String? = nil,
        legacySceneKey: String? = nil,
        viewport: HTMLBridgeViewportState = HTMLBridgeViewportState(),
        features: HTMLBridgeFeatureSummary? = nil,
        timestampMs: Double = 0,
        isFullscreen: Bool? = nil
    ) {
        self.type = type
        self.sceneKey = sceneKey
        self.sceneTitle = sceneTitle
        self.sceneSource = sceneSource
        self.rawSceneId = rawSceneId
        self.legacySceneKey = legacySceneKey
        self.viewport = viewport
        self.features = features
        self.timestampMs = timestampMs
        self.isFullscreen = isFullscreen
    }

    private enum CodingKeys: String, CodingKey {
        case type, sceneKey, sceneTitle, sceneSource
        case rawSceneId, legacySceneKey, viewport, features
        case isFullscreen, timestampMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(EventType.self, forKey: .type)
        sceneKey = try c.decodeIfPresent(String.self, forKey: .sceneKey) ?? ""
        sceneTitle = try c.decodeIfPresent(String.self, forKey: .sceneTitle) ?? ""
        sceneSource = (try? c.decodeIfPresent(HTMLSceneKeySource.self, forKey: .sceneSource)) ?? .fallback
        rawSceneId = try c.decodeIfPresent(String.self, forKey: .rawSceneId)
        legacySceneKey = try c.decodeIfPresent(String.self, forKey: .legacySceneKey)
        viewport = try c.decodeIfPresent(HTMLBridgeViewportState.self, forKey: .viewport) ?? HTMLBridgeViewportState()
        features = try c.decodeIfPresent(HTMLBridgeFeatureSummary.self, forKey: .features)
        isFullscreen = try c.decodeIfPresent(Bool.self, forKey: .isFullscreen)
        timestampMs = try c.decodeIfPresent(Double.self, forKey: .timestampMs) ?? 0
    }

    /// 兼容从 WKScriptMessage.body 或 JSON Data 解码。
    public static func decode(from data: Data) throws -> HTMLBridgeMessage {
        try JSONDecoder().decode(HTMLBridgeMessage.self, from: data)
    }

    /// 兼容从 JSON 字符串解码。
    public static func decode(fromJSONString json: String) throws -> HTMLBridgeMessage {
        guard let data = json.data(using: .utf8) else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: [], debugDescription: "无效 UTF-8 JSON 字符串")
            )
        }
        return try decode(from: data)
    }
}

// MARK: - InkHTMLBridge.js 注入脚本

/// 跨 iPadOS `WKWebView` 与 Mac 浏览器 `<iframe>` 复用的零副作用 HTML 锚定桥接脚本。
public enum InkHTMLBridgeScript: Sendable {
    /// WKWebView 注册的 `WKScriptMessageHandler` 名称。
    public static let messageHandlerName = "inkBridge"

    /// 浏览器 `window.parent.postMessage` 中的来源标识。
    public static let postMessageSource = "InkHTMLBridge"

    /// 供 `.atDocumentStart` 提前注入的纯网页全屏接管垫片（零 DOM 修改，与 `InkHTMLBridge.js` 幂等共存，防止页面在 `DOMContentLoaded` 前缓存旧 Fullscreen API 引用）。
    public static let earlyFullscreenShimSource: String = #"""
(function () {
  'use strict';

  var MESSAGE_SOURCE = 'InkHTMLBridge';
  var HANDLER_NAME = 'inkBridge';

  if (window.__INK_BRIDGE_FULLSCREEN_SHIM_INSTALLED__) {
    return;
  }
  window.__INK_BRIDGE_FULLSCREEN_SHIM_INSTALLED__ = true;

  var virtualFullscreenElement = null;

  function currentFullscreenElement() {
    if (!virtualFullscreenElement) return null;
    if (virtualFullscreenElement === document && document.documentElement) {
      virtualFullscreenElement = document.documentElement;
    }
    return virtualFullscreenElement;
  }

  function dispatchFullscreenEvents() {
    var names = ['fullscreenchange', 'webkitfullscreenchange'];
    for (var i = 0; i < names.length; i++) {
      try {
        var evt = typeof Event === 'function'
          ? new Event(names[i], { bubbles: true, cancelable: false })
          : null;
        if (!evt && document && document.createEvent) {
          evt = document.createEvent('Event');
          evt.initEvent(names[i], true, false);
        }
        if (evt && document && typeof document.dispatchEvent === 'function') {
          document.dispatchEvent(evt);
        }
      } catch (_) {}
    }
  }

  function buildFullscreenPayload(isFullscreen) {
    var state = null;
    try {
      if (typeof window.__inkBridgeGetState === 'function') {
        state = window.__inkBridgeGetState();
      }
    } catch (_) {}

    var docEl = document ? document.documentElement : null;
    var vw = window.innerWidth || (docEl ? docEl.clientWidth : 0) || 0;
    var vh = window.innerHeight || (docEl ? docEl.clientHeight : 0) || 0;
    var sx = Number(window.scrollX || window.pageXOffset || (docEl ? docEl.scrollLeft : 0) || 0);
    var sy = Number(window.scrollY || window.pageYOffset || (docEl ? docEl.scrollTop : 0) || 0);
    var fallbackTitle = (document && typeof document.title === 'string') ? document.title.replace(/\s+/g, ' ').trim() : '';

    var viewport = (state && state.viewport) ? state.viewport : {
      scrollX: sx,
      scrollY: sy,
      containerId: 'document',
      containerRect: { x: 0, y: 0, width: vw, height: vh },
      contentWidth: vw,
      contentHeight: vh,
      zoom: 1,
      isDocumentScroll: true,
      viewportWidth: vw,
      viewportHeight: vh
    };

    return {
      type: 'fullscreenChange',
      isFullscreen: Boolean(isFullscreen),
      sceneKey: (state && state.sceneKey) ? state.sceneKey : 'doc:default',
      sceneTitle: (state && typeof state.sceneTitle === 'string') ? state.sceneTitle : fallbackTitle,
      sceneSource: (state && state.sceneSource) ? state.sceneSource : 'fallback',
      rawSceneId: (state && state.rawSceneId) ? state.rawSceneId : null,
      legacySceneKey: (state && state.legacySceneKey) ? state.legacySceneKey : null,
      viewport: viewport,
      timestampMs: Date.now()
    };
  }

  function notifyFullscreenChange(isFullscreen) {
    var payload = buildFullscreenPayload(isFullscreen);

    // 1. iPadOS WKWebView
    try {
      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[HANDLER_NAME]) {
        window.webkit.messageHandlers[HANDLER_NAME].postMessage(payload);
      }
    } catch (_) {}

    // 2. Mac 浏览器测试版 iframe
    try {
      if (window.parent && window.parent !== window && typeof window.parent.postMessage === 'function') {
        window.parent.postMessage({
          source: MESSAGE_SOURCE,
          type: payload.type,
          isFullscreen: payload.isFullscreen,
          sceneKey: payload.sceneKey,
          sceneTitle: payload.sceneTitle,
          sceneSource: payload.sceneSource,
          rawSceneId: payload.rawSceneId,
          legacySceneKey: payload.legacySceneKey,
          viewport: payload.viewport,
          timestampMs: payload.timestampMs
        }, '*');
      }
    } catch (_) {}

    // 3. 本地宿主监听钩子（无 DOM 副作用，便于自动化测试断言）
    try {
      if (typeof window.__inkBridgeOnMessage === 'function') {
        window.__inkBridgeOnMessage(payload);
      }
      if (typeof CustomEvent === 'function') {
        window.dispatchEvent(new CustomEvent('inkbridge:message', { detail: payload }));
      }
    } catch (_) {}
  }

  function requestFullscreenImpl() {
    var target = (this && this.nodeType === 1)
      ? this
      : ((document && (document.documentElement || document.body)) || document);
    virtualFullscreenElement = target;
    notifyFullscreenChange(true);
    dispatchFullscreenEvents();
    return Promise.resolve();
  }

  function exitFullscreenImpl() {
    virtualFullscreenElement = null;
    notifyFullscreenChange(false);
    dispatchFullscreenEvents();
    return Promise.resolve();
  }

  function defineMethod(target, name, fn) {
    if (!target) return;
    try {
      Object.defineProperty(target, name, {
        configurable: true,
        writable: true,
        value: fn
      });
    } catch (_) {
      try {
        target[name] = fn;
      } catch (__) {}
    }
  }

  function defineGetter(target, name, getter) {
    if (!target) return;
    try {
      Object.defineProperty(target, name, {
        configurable: true,
        enumerable: true,
        get: getter
      });
    } catch (_) {}
  }

  var elemTargets = [];
  if (typeof Element !== 'undefined' && Element.prototype) {
    elemTargets.push(Element.prototype);
  }
  if (typeof HTMLElement !== 'undefined' && HTMLElement.prototype) {
    elemTargets.push(HTMLElement.prototype);
  }
  for (var e = 0; e < elemTargets.length; e++) {
    defineMethod(elemTargets[e], 'requestFullscreen', requestFullscreenImpl);
    defineMethod(elemTargets[e], 'webkitRequestFullscreen', requestFullscreenImpl);
    defineMethod(elemTargets[e], 'webkitRequestFullScreen', requestFullscreenImpl);
  }

  var docTargets = [];
  if (typeof Document !== 'undefined' && Document.prototype) {
    docTargets.push(Document.prototype);
  }
  if (typeof document !== 'undefined' && document) {
    docTargets.push(document);
  }
  for (var i = 0; i < docTargets.length; i++) {
    var dt = docTargets[i];
    defineMethod(dt, 'exitFullscreen', exitFullscreenImpl);
    defineMethod(dt, 'webkitExitFullscreen', exitFullscreenImpl);
    defineMethod(dt, 'webkitCancelFullScreen', exitFullscreenImpl);
    defineGetter(dt, 'fullscreenElement', currentFullscreenElement);
    defineGetter(dt, 'webkitFullscreenElement', currentFullscreenElement);
    defineGetter(dt, 'webkitCurrentFullScreenElement', currentFullscreenElement);
    defineGetter(dt, 'fullscreenEnabled', function () { return true; });
    defineGetter(dt, 'webkitFullscreenEnabled', function () { return true; });
    defineGetter(dt, 'webkitIsFullScreen', function () { return Boolean(currentFullscreenElement()); });
  }

  window.__inkBridgeSetFullscreen = function (active) {
    var nextActive = Boolean(active);
    var wasActive = Boolean(currentFullscreenElement());
    if (nextActive) {
      virtualFullscreenElement = virtualFullscreenElement || (document && (document.documentElement || document.body)) || document;
    } else {
      virtualFullscreenElement = null;
    }
    if (wasActive !== nextActive) {
      dispatchFullscreenEvents();
    }
    return Boolean(currentFullscreenElement());
  };
})();
"""#

    /// 完整可注入的 `InkHTMLBridge.js` 源码（零 DOM 修改，自动适配全屏 100dvh 舞台、网页全屏原生接管与多章节 Tab 课件）。
    public static let source: String = #"""
(function () {
  'use strict';

  var MESSAGE_SOURCE = 'InkHTMLBridge';
  var HANDLER_NAME = 'inkBridge';

  // 幂等安装网页全屏原生接管垫片（若已由 earlyFullscreenShimSource 在 documentStart 安装则自动跳过）
  (function installFullscreenShim() {
    if (window.__INK_BRIDGE_FULLSCREEN_SHIM_INSTALLED__) {
      return;
    }
    window.__INK_BRIDGE_FULLSCREEN_SHIM_INSTALLED__ = true;

    var virtualFullscreenElement = null;

    function currentFullscreenElement() {
      if (!virtualFullscreenElement) return null;
      if (virtualFullscreenElement === document && document.documentElement) {
        virtualFullscreenElement = document.documentElement;
      }
      return virtualFullscreenElement;
    }

    function dispatchFullscreenEvents() {
      var names = ['fullscreenchange', 'webkitfullscreenchange'];
      for (var i = 0; i < names.length; i++) {
        try {
          var evt = typeof Event === 'function'
            ? new Event(names[i], { bubbles: true, cancelable: false })
            : null;
          if (!evt && document && document.createEvent) {
            evt = document.createEvent('Event');
            evt.initEvent(names[i], true, false);
          }
          if (evt && document && typeof document.dispatchEvent === 'function') {
            document.dispatchEvent(evt);
          }
        } catch (_) {}
      }
    }

    function buildFullscreenPayload(isFullscreen) {
      var state = null;
      try {
        if (typeof window.__inkBridgeGetState === 'function') {
          state = window.__inkBridgeGetState();
        }
      } catch (_) {}

      var docEl = document ? document.documentElement : null;
      var vw = window.innerWidth || (docEl ? docEl.clientWidth : 0) || 0;
      var vh = window.innerHeight || (docEl ? docEl.clientHeight : 0) || 0;
      var sx = Number(window.scrollX || window.pageXOffset || (docEl ? docEl.scrollLeft : 0) || 0);
      var sy = Number(window.scrollY || window.pageYOffset || (docEl ? docEl.scrollTop : 0) || 0);
      var fallbackTitle = (document && typeof document.title === 'string') ? document.title.replace(/\s+/g, ' ').trim() : '';

      var viewport = (state && state.viewport) ? state.viewport : {
        scrollX: sx,
        scrollY: sy,
        containerId: 'document',
        containerRect: { x: 0, y: 0, width: vw, height: vh },
        contentWidth: vw,
        contentHeight: vh,
        zoom: 1,
        isDocumentScroll: true,
        viewportWidth: vw,
        viewportHeight: vh
      };

      return {
        type: 'fullscreenChange',
        isFullscreen: Boolean(isFullscreen),
        sceneKey: (state && state.sceneKey) ? state.sceneKey : 'doc:default',
        sceneTitle: (state && typeof state.sceneTitle === 'string') ? state.sceneTitle : fallbackTitle,
        sceneSource: (state && state.sceneSource) ? state.sceneSource : 'fallback',
        rawSceneId: (state && state.rawSceneId) ? state.rawSceneId : null,
        legacySceneKey: (state && state.legacySceneKey) ? state.legacySceneKey : null,
        viewport: viewport,
        timestampMs: Date.now()
      };
    }

    function notifyFullscreenChange(isFullscreen) {
      var payload = buildFullscreenPayload(isFullscreen);

      // 1. iPadOS WKWebView
      try {
        if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[HANDLER_NAME]) {
          window.webkit.messageHandlers[HANDLER_NAME].postMessage(payload);
        }
      } catch (_) {}

      // 2. Mac 浏览器测试版 iframe
      try {
        if (window.parent && window.parent !== window && typeof window.parent.postMessage === 'function') {
          window.parent.postMessage({
            source: MESSAGE_SOURCE,
            type: payload.type,
            isFullscreen: payload.isFullscreen,
            sceneKey: payload.sceneKey,
            sceneTitle: payload.sceneTitle,
            sceneSource: payload.sceneSource,
            rawSceneId: payload.rawSceneId,
            legacySceneKey: payload.legacySceneKey,
            viewport: payload.viewport,
            timestampMs: payload.timestampMs
          }, '*');
        }
      } catch (_) {}

      // 3. 本地宿主监听钩子（无 DOM 副作用，便于自动化测试断言）
      try {
        if (typeof window.__inkBridgeOnMessage === 'function') {
          window.__inkBridgeOnMessage(payload);
        }
        if (typeof CustomEvent === 'function') {
          window.dispatchEvent(new CustomEvent('inkbridge:message', { detail: payload }));
        }
      } catch (_) {}
    }

    function requestFullscreenImpl() {
      var target = (this && this.nodeType === 1)
        ? this
        : ((document && (document.documentElement || document.body)) || document);
      virtualFullscreenElement = target;
      notifyFullscreenChange(true);
      dispatchFullscreenEvents();
      return Promise.resolve();
    }

    function exitFullscreenImpl() {
      virtualFullscreenElement = null;
      notifyFullscreenChange(false);
      dispatchFullscreenEvents();
      return Promise.resolve();
    }

    function defineMethod(target, name, fn) {
      if (!target) return;
      try {
        Object.defineProperty(target, name, {
          configurable: true,
          writable: true,
          value: fn
        });
      } catch (_) {
        try {
          target[name] = fn;
        } catch (__) {}
      }
    }

    function defineGetter(target, name, getter) {
      if (!target) return;
      try {
        Object.defineProperty(target, name, {
          configurable: true,
          enumerable: true,
          get: getter
        });
      } catch (_) {}
    }

    var elemTargets = [];
    if (typeof Element !== 'undefined' && Element.prototype) {
      elemTargets.push(Element.prototype);
    }
    if (typeof HTMLElement !== 'undefined' && HTMLElement.prototype) {
      elemTargets.push(HTMLElement.prototype);
    }
    for (var e = 0; e < elemTargets.length; e++) {
      defineMethod(elemTargets[e], 'requestFullscreen', requestFullscreenImpl);
      defineMethod(elemTargets[e], 'webkitRequestFullscreen', requestFullscreenImpl);
      defineMethod(elemTargets[e], 'webkitRequestFullScreen', requestFullscreenImpl);
    }

    var docTargets = [];
    if (typeof Document !== 'undefined' && Document.prototype) {
      docTargets.push(Document.prototype);
    }
    if (typeof document !== 'undefined' && document) {
      docTargets.push(document);
    }
    for (var i = 0; i < docTargets.length; i++) {
      var dt = docTargets[i];
      defineMethod(dt, 'exitFullscreen', exitFullscreenImpl);
      defineMethod(dt, 'webkitExitFullscreen', exitFullscreenImpl);
      defineMethod(dt, 'webkitCancelFullScreen', exitFullscreenImpl);
      defineGetter(dt, 'fullscreenElement', currentFullscreenElement);
      defineGetter(dt, 'webkitFullscreenElement', currentFullscreenElement);
      defineGetter(dt, 'webkitCurrentFullScreenElement', currentFullscreenElement);
      defineGetter(dt, 'fullscreenEnabled', function () { return true; });
      defineGetter(dt, 'webkitFullscreenEnabled', function () { return true; });
      defineGetter(dt, 'webkitIsFullScreen', function () { return Boolean(currentFullscreenElement()); });
    }

    window.__inkBridgeSetFullscreen = function (active) {
      var nextActive = Boolean(active);
      var wasActive = Boolean(currentFullscreenElement());
      if (nextActive) {
        virtualFullscreenElement = virtualFullscreenElement || (document && (document.documentElement || document.body)) || document;
      } else {
        virtualFullscreenElement = null;
      }
      if (wasActive !== nextActive) {
        dispatchFullscreenEvents();
      }
      return Boolean(currentFullscreenElement());
    };
  })();

  if (window.__INK_BRIDGE_INSTALLED__) {
    if (typeof window.__inkBridgeForceSync === 'function') {
      window.__inkBridgeForceSync('ready');
    }
    return;
  }
  window.__INK_BRIDGE_INSTALLED__ = true;

  var containerIdMap = typeof WeakMap === 'function' ? new WeakMap() : null;
  var syntheticCounter = 0;
  var activeScrollElement = null;
  var lastSceneKey = '';
  var lastViewportSig = '';
  var scrollRafId = 0;
  var sceneRafId = 0;
  var pendingScrollTarget = null;
  var MUTATION_THROTTLE_MS = 80;
  var lastMutationSceneCheckAt = 0;
  var mutationTrailingTimerId = 0;
  var transitionFollowupTimerId = 0;
  var transitionPumpRafId = 0;
  var transitionPumpDeadline = 0;
  var activeTransitionCount = 0;
  var layoutResizeObserver = null;
  var observedResizeTargets = typeof WeakSet === 'function' ? new WeakSet() : null;
  var observedResizeList = [];
  var lastPrimaryNavContainer = null;

  function safeTrim(str) {
    return typeof str === 'string' ? str.replace(/\s+/g, ' ').trim() : '';
  }

  function normalizeSceneSegment(raw) {
    var text = safeTrim(raw);
    if (!text) return '';
    // 保留汉字、拉丁字母、数字、下划线与连字符，其余分隔符折叠为单连字符
    var normalized = text
      .toLowerCase()
      .replace(/[\s/\\|:：·•—–()（）【】\[\]《》<>.,，。;；!！?？'"`~@#%^&*+=]+/g, '-')
      .replace(/-+/g, '-')
      .replace(/^-|-$/g, '');
    return normalized.slice(0, 88);
  }

  function isElementVisible(el) {
    if (!el || el.nodeType !== 1) return false;
    if (el.hidden || el.getAttribute('aria-hidden') === 'true') return false;
    var cls = typeof el.className === 'string' ? el.className : '';
    if (/\b(visually-hidden|sr-only|screen-reader-only)\b/.test(cls)) return false;
    var style = window.getComputedStyle(el);
    if (!style || style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity) === 0) {
      return false;
    }
    var rect = el.getBoundingClientRect();
    return rect.width > 1 && rect.height > 1;
  }

  function isNavigationAside(asideEl) {
    if (!asideEl || asideEl.nodeType !== 1) return false;
    var role = asideEl.getAttribute ? (asideEl.getAttribute('role') || '').toLowerCase() : '';
    if (role === 'navigation') return true;
    var idAndClass = ((asideEl.id || '') + ' ' + (typeof asideEl.className === 'string' ? asideEl.className : '')).toLowerCase();
    if (/\b(sidebar|sidenav|toc|drawer|nav-list|catalog|outline|directory|menu|nav)\b/.test(idAndClass)) {
      return true;
    }
    // 位于 main / [role="main"] / .slide 内部且无侧栏语义的 <aside> 通常是右侧图像/推演面板，非目录侧栏
    if (asideEl.closest && asideEl.closest('main, [role="main"], .slide')) {
      return false;
    }
    return true;
  }

  function isNavigationLikeElement(el) {
    if (!el || el.nodeType !== 1) return false;
    if (el.closest && el.closest('nav, [role="navigation"], .sidebar, .sidenav, .toc, .menu')) {
      return true;
    }
    var asideAncestor = el.closest ? el.closest('aside') : null;
    if (asideAncestor && isNavigationAside(asideAncestor)) {
      return true;
    }
    var idAndClass = ((el.id || '') + ' ' + (typeof el.className === 'string' ? el.className : '')).toLowerCase();
    return /\b(sidebar|sidenav|side-nav|left-nav|toc|drawer|nav-list)\b/.test(idAndClass);
  }

  function isNonScrollableMediaOrCanvas(el) {
    if (!el || el.nodeType !== 1) return true;
    var tag = el.tagName ? el.tagName.toUpperCase() : '';
    if (tag === 'CANVAS' || tag === 'SVG' || tag === 'VIDEO' || tag === 'AUDIO' || tag === 'IFRAME' || tag === 'IMG') {
      return true;
    }
    return false;
  }

  function isScrollableElement(el) {
    if (!el || el.nodeType !== 1 || el === document.documentElement || el === document.body) {
      return false;
    }
    if (isNonScrollableMediaOrCanvas(el)) return false;
    if (el.hidden || el.getAttribute('aria-hidden') === 'true') return false;
    var style = window.getComputedStyle(el);
    if (!style || style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity) === 0) {
      return false;
    }
    var oy = style.overflowY;
    var ox = style.overflowX;
    var allowsY = oy === 'auto' || oy === 'scroll' || oy === 'overlay';
    var allowsX = ox === 'auto' || ox === 'scroll' || ox === 'overlay';
    if (!allowsY && !allowsX) return false;
    var canScrollY = allowsY && (el.scrollHeight > el.clientHeight + 4);
    var canScrollX = allowsX && (el.scrollWidth > el.clientWidth + 4);
    if (!canScrollY && !canScrollX) return false;
    var rect = el.getBoundingClientRect();
    return rect.width > 1 && rect.height > 1;
  }

  function isDocumentScrollable() {
    var docEl = document.documentElement;
    var body = document.body;
    if (!docEl || !body) return true;
    var bodyStyle = window.getComputedStyle(body);
    var htmlStyle = window.getComputedStyle(docEl);
    var overflowHidden =
      (bodyStyle && (bodyStyle.overflow === 'hidden' || bodyStyle.overflowY === 'hidden')) ||
      (htmlStyle && (htmlStyle.overflow === 'hidden' || htmlStyle.overflowY === 'hidden'));
    var scroller = document.scrollingElement || docEl;
    var hasScrollRange =
      (scroller.scrollHeight - window.innerHeight > 2) ||
      (scroller.scrollWidth - window.innerWidth > 2);
    return !overflowHidden && hasScrollRange;
  }

  function getStableContainerId(el) {
    if (!el || el === document || el === window || el === document.documentElement || el === document.body) {
      return 'document';
    }
    if (el.id && safeTrim(el.id)) {
      return 'id:' + safeTrim(el.id);
    }
    if (containerIdMap && containerIdMap.has(el)) {
      return containerIdMap.get(el);
    }
    // 构造稳定且零 DOM 副作用的路径签名
    var parts = [];
    var cur = el;
    var depth = 0;
    while (cur && cur.nodeType === 1 && cur !== document.body && depth < 4) {
      var seg = cur.tagName.toLowerCase();
      if (cur.id) {
        seg += '#' + cur.id;
        parts.unshift(seg);
        break;
      }
      var cls = typeof cur.className === 'string' ? safeTrim(cur.className) : '';
      if (cls) {
        var stableClasses = cls.split(' ').filter(function (token) {
          if (!token) return false;
          return !/^(active|is-active|open|is-open|hover|is-hover|focus|is-focused|selected|is-selected|dragging|is-dragging|scrolling|is-scrolling|hidden|is-hidden|collapsed|expanded|animating)$/.test(token);
        }).sort().slice(0, 2);
        if (stableClasses.length) {
          seg += '.' + stableClasses.join('.');
        }
      }
      var parent = cur.parentElement;
      if (parent) {
        var idx = 0;
        var siblings = parent.children;
        for (var i = 0; i < siblings.length; i++) {
          if (siblings[i] === cur) {
            idx = i;
            break;
          }
        }
        seg += '[' + idx + ']';
      }
      parts.unshift(seg);
      cur = parent;
      depth++;
    }
    var cid = parts.length ? ('el:' + parts.join('>')) : ('el:scroll-' + (++syntheticCounter));
    if (containerIdMap) {
      containerIdMap.set(el, cid);
    }
    return cid;
  }

  function findPrimaryInternalScrollContainer() {
    var preferredSelectors = [
      '.stage-scroll',
      'main [class*="scroll"]',
      'main',
      '[role="main"]',
      '.stage',
      '.content-scroll',
      '.workspace-scroll',
      '.slides-container'
    ];
    var bestEl = null;
    var bestArea = 0;

    for (var s = 0; s < preferredSelectors.length; s++) {
      var list = document.querySelectorAll(preferredSelectors[s]);
      for (var i = 0; i < list.length; i++) {
        var candidate = list[i];
        if (!isScrollableElement(candidate)) continue;
        if (isNavigationLikeElement(candidate)) continue;
        var rect = candidate.getBoundingClientRect();
        var area = rect.width * rect.height;
        if (area > bestArea) {
          bestArea = area;
          bestEl = candidate;
        }
      }
      if (bestEl) return bestEl;
    }

    // 兜底遍历可见块级容器，优先选面积最大且非侧边栏的内部滚动舞台
    var all = document.querySelectorAll('div, section, article, main');
    for (var j = 0; j < all.length; j++) {
      var node = all[j];
      if (!isScrollableElement(node)) continue;
      if (isNavigationLikeElement(node)) continue;
      var r = node.getBoundingClientRect();
      var a = r.width * r.height;
      if (a > bestArea && r.width >= 200 && r.height >= 160) {
        bestArea = a;
        bestEl = node;
      }
    }
    return bestEl;
  }

  function computeZoom() {
    var scale = 1;
    if (window.visualViewport && typeof window.visualViewport.scale === 'number' && window.visualViewport.scale > 0) {
      scale = window.visualViewport.scale;
    }
    return scale;
  }

  function parseZIndex(style) {
    if (!style || !style.zIndex || style.zIndex === 'auto') return 0;
    var z = parseInt(style.zIndex, 10);
    return isNaN(z) ? 0 : z;
  }

  function hasModalBackdropBackground(style) {
    if (!style) return false;
    var bf = style.backdropFilter || style.webkitBackdropFilter || '';
    if (bf && bf !== 'none') return true;
    var bg = style.backgroundColor || '';
    if (!bg || bg === 'transparent') return false;
    var rgbaMatch = bg.match(/rgba\s*\(\s*\d+\s*,\s*\d+\s*,\s*\d+\s*,\s*([0-9.]+)\s*\)/i);
    if (rgbaMatch) {
      var a = parseFloat(rgbaMatch[1]);
      if (!isNaN(a) && a >= 0.08 && a <= 0.96) return true;
    }
    var slashMatch = bg.match(/rgb\s*\([^)]*\/\s*([0-9.]+)(%?)\s*\)/i);
    if (slashMatch) {
      var raw = parseFloat(slashMatch[1]);
      var alpha = slashMatch[2] === '%' ? (raw / 100) : raw;
      if (!isNaN(alpha) && alpha >= 0.08 && alpha <= 0.96) return true;
    }
    return false;
  }

  function hasModalSemanticHint(el) {
    if (!el || el.nodeType !== 1) return false;
    if (el.getAttribute && (el.getAttribute('data-modal') || el.getAttribute('data-dialog'))) {
      return true;
    }
    var idAndClass = ((el.id || '') + ' ' + (typeof el.className === 'string' ? el.className : '')).toLowerCase();
    return /(modal|popup|lightbox|overlay|dialog|preview|zoom|backdrop|mask|sheet)/.test(idAndClass);
  }

  function isAppRootCandidate(el, isExplicitDialog) {
    if (!el || el.nodeType !== 1) return true;
    if (el === document.documentElement || el === document.body) return true;
    var tag = el.tagName ? el.tagName.toUpperCase() : '';
    if (tag === 'HTML' || tag === 'BODY' || tag === 'MAIN' || tag === 'HEADER' || tag === 'FOOTER' || tag === 'NAV') {
      return !isExplicitDialog;
    }
    var id = safeTrim(el.id || '').toLowerCase();
    if (/^(app|root|__next|__nuxt|app-root|main-app|page-root|layout|workspace)$/.test(id)) {
      return true;
    }
    var cls = typeof el.className === 'string' ? el.className.toLowerCase() : '';
    if (/\b(app-root|app-shell|page-shell|main-layout|course-layout)\b/.test(cls)) {
      return true;
    }
    if (!isExplicitDialog && el.querySelector) {
      var mainNode = el.querySelector('main, [role="main"]');
      if (mainNode) return true;
    }
    return false;
  }

  function isModalCandidateVisible(el, vw, vh, precomputedStyle) {
    if (!el || el.nodeType !== 1 || el === document.documentElement || el === document.body) {
      return null;
    }
    if (el.hidden || (el.getAttribute && el.getAttribute('aria-hidden') === 'true')) {
      return null;
    }
    var ownStyle = precomputedStyle || window.getComputedStyle(el);
    if (!ownStyle || ownStyle.display === 'none' || ownStyle.visibility === 'hidden') {
      return null;
    }
    var ownOp = parseFloat(ownStyle.opacity);
    if (!isNaN(ownOp) && ownOp <= 0.05) {
      return null;
    }
    var rect = el.getBoundingClientRect ? el.getBoundingClientRect() : null;
    if (!rect || rect.width < 180 || rect.height < 100) {
      return null;
    }
    if (vw > 0 && vh > 0) {
      var right = typeof rect.right === 'number' ? rect.right : (rect.left + rect.width);
      var bottom = typeof rect.bottom === 'number' ? rect.bottom : (rect.top + rect.height);
      if (right <= 8 || rect.left >= vw - 8 || bottom <= 8 || rect.top >= vh - 8) {
        return null;
      }
    }
    var cur = el.parentElement;
    var depth = 1;
    while (cur && cur.nodeType === 1 && cur !== document.documentElement && depth < 16) {
      if (cur.hidden || (cur.getAttribute && cur.getAttribute('aria-hidden') === 'true')) {
        return null;
      }
      var st = window.getComputedStyle(cur);
      if (!st || st.display === 'none' || st.visibility === 'hidden') {
        return null;
      }
      var op = parseFloat(st.opacity);
      if (!isNaN(op) && op <= 0.05) {
        return null;
      }
      cur = cur.parentElement;
      depth++;
    }
    return { rect: rect, style: ownStyle };
  }

  function hasModalCardOrCloseButton(el, elRect) {
    if (!el || el.nodeType !== 1) return false;
    if (el.querySelectorAll) {
      var closeNodes = el.querySelectorAll('button, [role="button"], [class*="close"], [class*="Close"], [aria-label*="关闭"], [aria-label*="close"], [aria-label*="Close"], [title*="关闭"], [title*="close"], [title*="Close"]');
      for (var i = 0; i < closeNodes.length; i++) {
        var btn = closeNodes[i];
        if (!isElementVisible(btn)) continue;
        var cls = typeof btn.className === 'string' ? btn.className.toLowerCase() : '';
        var lbl = safeTrim((btn.getAttribute && (btn.getAttribute('aria-label') || btn.getAttribute('title'))) || btn.textContent || '');
        if (/close|dismiss|cancel/.test(cls) || /^(\u00d7|\u2715|\u2716|x|关闭|收起|返回|close)$/i.test(lbl) || /关闭/.test(lbl)) {
          return true;
        }
      }
    }
    var children = el.children || [];
    for (var c = 0; c < children.length; c++) {
      var child = children[c];
      if (!isElementVisible(child)) continue;
      var cr = child.getBoundingClientRect ? child.getBoundingClientRect() : null;
      if (cr && cr.width >= 160 && cr.height >= 80) {
        if (cr.width < elRect.width * 0.96 || cr.height < elRect.height * 0.96) {
          return true;
        }
      }
    }
    if (el.querySelector && el.querySelector('h1, h2, h3, h4, img, svg, canvas, video, table, .card, [role="dialog"]')) {
      return true;
    }
    return safeTrim(el.textContent).length >= 4;
  }

  function findInnerModalCard(overlayEl, overlayRect, vw, vh) {
    if (!overlayEl || !overlayEl.children) return overlayEl;
    if (overlayEl.getAttribute && (overlayEl.getAttribute('role') === 'dialog' || overlayEl.getAttribute('role') === 'alertdialog')) {
      return overlayEl;
    }
    var isLargeBackdrop = vw > 0 && vh > 0 && overlayRect.width >= vw * 0.6 && overlayRect.height >= vh * 0.6;
    if (!isLargeBackdrop) return overlayEl;

    if (overlayEl.querySelector) {
      var explicitInner = overlayEl.querySelector('[role="dialog"], [role="alertdialog"], .modal-card, .modal-content, .modal-dialog, .modal-box, .popup-card, .dialog-card, .lightbox-content');
      if (explicitInner && isModalCandidateVisible(explicitInner, vw, vh)) {
        return explicitInner;
      }
    }

    var bestCard = null;
    var bestArea = 0;
    var queue = [];
    var kids = overlayEl.children || [];
    for (var i = 0; i < kids.length; i++) queue.push({ node: kids[i], depth: 1 });

    while (queue.length > 0) {
      var item = queue.shift();
      var node = item.node;
      var vis = isModalCandidateVisible(node, vw, vh);
      if (!vis) continue;
      var nr = vis.rect;
      if (nr.width < overlayRect.width * 0.96 || nr.height < overlayRect.height * 0.96) {
        var area = nr.width * nr.height;
        if (area > bestArea) {
          bestArea = area;
          bestCard = node;
        }
      } else if (item.depth < 2 && node.children) {
        for (var j = 0; j < node.children.length; j++) {
          queue.push({ node: node.children[j], depth: item.depth + 1 });
        }
      }
    }
    return bestCard || overlayEl;
  }

  function findScrollableElementInModal(cardEl, overlayEl) {
    if (cardEl && isScrollableElement(cardEl)) {
      return cardEl;
    }
    if (cardEl && cardEl.querySelectorAll) {
      var candidates = cardEl.querySelectorAll('div, section, article, main, ul, ol');
      var best = null;
      var bestArea = 0;
      for (var i = 0; i < candidates.length; i++) {
        var node = candidates[i];
        if (!isScrollableElement(node)) continue;
        var r = node.getBoundingClientRect();
        var area = r.width * r.height;
        if (area > bestArea && r.width >= 160 && r.height >= 80) {
          bestArea = area;
          best = node;
        }
      }
      if (best) return best;
    }
    if (overlayEl && overlayEl !== cardEl && isScrollableElement(overlayEl)) {
      return overlayEl;
    }
    return null;
  }

  function extractCleanNodeText(node) {
    if (!node) return '';
    if (node.nodeType === 3) return safeTrim(node.nodeValue || '');
    if (node.nodeType !== 1) return '';
    var tag = node.tagName ? node.tagName.toUpperCase() : '';
    if (tag === 'BUTTON' || tag === 'SCRIPT' || tag === 'STYLE') {
      var cls = typeof node.className === 'string' ? node.className.toLowerCase() : '';
      var t = safeTrim(node.textContent || '');
      if (tag !== 'BUTTON' || /close|dismiss/.test(cls) || /^(\u00d7|\u2715|\u2716|x|关闭|收起|close)$/i.test(t)) {
        return '';
      }
    }
    if (node.childNodes && node.childNodes.length > 0) {
      var parts = [];
      for (var i = 0; i < node.childNodes.length; i++) {
        var piece = extractCleanNodeText(node.childNodes[i]);
        if (piece) parts.push(piece);
      }
      return safeTrim(parts.join(' '));
    }
    return safeTrim(node.textContent || '');
  }

  function findModalHeading(cardEl) {
    if (!cardEl || !cardEl.querySelectorAll) return '';
    var selectors = [
      'h1, h2, h3, h4',
      '.modal-title, .dialog-title, .card-title, .popup-title, .title',
      'header'
    ];
    for (var s = 0; s < selectors.length; s++) {
      var nodes = cardEl.querySelectorAll(selectors[s]);
      for (var i = 0; i < nodes.length; i++) {
        var n = nodes[i];
        if (!isElementVisible(n)) continue;
        var text = extractCleanNodeText(n);
        if (text) return text;
      }
    }
    return '';
  }

  function isGenericModalContainerId(rawId) {
    var low = safeTrim(rawId || '').toLowerCase();
    if (!low) return true;
    return /^(?:app-?|main-?|global-?|common-?|shared-?|example-?|card-?|detail-?|info-?|content-?|image-?|img-?|zoom-?|preview-?)?(?:modal|dialog|popup|overlay|lightbox|backdrop|sheet|drawer|card)(?:-(?:overlay|backdrop|mask|wrapper|wrap|container|box|card|dialog|modal|popup|content|body|root|view|panel))?$/.test(low);
  }

  function extractModalIdentity(cardEl, overlayEl) {
    function readAttr(names) {
      var targets = [cardEl, overlayEl];
      for (var t = 0; t < targets.length; t++) {
        var el = targets[t];
        if (!el || !el.getAttribute) continue;
        for (var k = 0; k < names.length; k++) {
          var v = safeTrim(el.getAttribute(names[k]) || '');
          if (v) return v;
        }
      }
      return '';
    }

    var explicitAttr = readAttr(['data-scene-id', 'data-modal']);
    var elemId = safeTrim((cardEl && cardEl.id) || (overlayEl && overlayEl.id) || '');
    var ariaLabel = readAttr(['aria-label']);
    var heading = findModalHeading(cardEl) || (overlayEl !== cardEl ? findModalHeading(overlayEl) : '');
    var snippet = extractCleanNodeText(cardEl).slice(0, 40);
    if (!snippet && cardEl && cardEl.querySelector) {
      var img = cardEl.querySelector('img[alt]');
      if (img) snippet = safeTrim(img.getAttribute('alt') || '').slice(0, 40);
    }

    var rawToken = '';
    if (explicitAttr) {
      rawToken = explicitAttr;
    } else if (elemId) {
      if (isGenericModalContainerId(elemId) && (heading || ariaLabel || snippet)) {
        rawToken = elemId + '-' + (heading || ariaLabel || snippet);
      } else {
        rawToken = elemId;
      }
    } else if (ariaLabel) {
      rawToken = ariaLabel;
    } else if (heading) {
      rawToken = heading;
    } else if (snippet) {
      rawToken = snippet;
    } else {
      rawToken = 'overlay';
    }

    var normalized = normalizeSceneSegment(rawToken) || 'overlay';
    var title = heading || ariaLabel || explicitAttr || elemId || snippet || '悬浮卡片';
    return {
      sceneKey: 'modal:' + normalized,
      sceneTitle: title,
      rawSceneId: rawToken
    };
  }

  function collectSemanticModalCandidates(seen) {
    var nodes = [];
    if (!document.querySelectorAll) return nodes;
    var semantic = document.querySelectorAll(
      'dialog[open], [role="dialog"], [role="alertdialog"], [aria-modal="true"], ' +
      '[class*="modal"], [class*="popup"], [class*="lightbox"], [class*="overlay"], [class*="dialog"], ' +
      '[class*="backdrop"], [class*="mask"], [class*="preview"], [class*="zoom"], ' +
      '[id*="modal"], [id*="popup"], [id*="lightbox"], [id*="overlay"], [id*="dialog"], ' +
      '[data-modal], [data-dialog], [style*="fixed"]'
    );
    for (var i = 0; i < semantic.length; i++) {
      var el = semantic[i];
      if (!el || el.nodeType !== 1 || el === document.documentElement || el === document.body) continue;
      if (seen) {
        if (seen.has(el)) continue;
        seen.add(el);
      } else if (nodes.indexOf(el) !== -1) {
        continue;
      }
      nodes.push(el);
    }
    return nodes;
  }

  function collectBodyFallbackModalCandidates(seen) {
    var nodes = [];
    if (!document.body || !document.body.children) return nodes;
    var queue = [];
    var rootKids = document.body.children;
    for (var r = 0; r < rootKids.length; r++) {
      queue.push({ node: rootKids[r], depth: 1 });
    }
    var visited = 0;
    while (queue.length > 0 && visited < 200) {
      var entry = queue.shift();
      var el = entry.node;
      if (!el || el.nodeType !== 1 || el === document.documentElement || el === document.body) continue;
      var tag = el.tagName ? el.tagName.toUpperCase() : '';
      if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'LINK' || tag === 'META' || tag === 'SVG' || tag === 'TEMPLATE') {
        continue;
      }
      visited++;
      var isDuplicate = seen ? seen.has(el) : (nodes.indexOf(el) !== -1);
      if (!isDuplicate) {
        if (seen) seen.add(el);
        nodes.push(el);
      }
      if (entry.depth < 3 && el.children && (tag === 'DIV' || tag === 'SECTION' || tag === 'ARTICLE' || tag === 'ASIDE' || tag === 'DIALOG' || tag === 'MAIN')) {
        for (var k = 0; k < el.children.length; k++) {
          queue.push({ node: el.children[k], depth: entry.depth + 1 });
        }
      }
    }
    return nodes;
  }

  function evaluateModalCandidates(candidates, vw, vh, matched, orderOffset) {
    for (var i = 0; i < candidates.length; i++) {
      var el = candidates[i];
      if (!el || el.nodeType !== 1 || el === document.documentElement || el === document.body) {
        continue;
      }
      // 零回流快速初筛 1：跳过 hidden / aria-hidden="true" 与轻提示
      if (el.hidden || (el.getAttribute && el.getAttribute('aria-hidden') === 'true')) {
        continue;
      }

      var tag = el.tagName ? el.tagName.toUpperCase() : '';
      var role = el.getAttribute ? (el.getAttribute('role') || '').toLowerCase() : '';
      var ariaModal = el.getAttribute ? (el.getAttribute('aria-modal') || '').toLowerCase() : '';
      var cls = typeof el.className === 'string' ? el.className.toLowerCase() : '';

      if (role === 'tooltip' || role === 'status' || /\b(toast|snackbar|tooltip)\b/.test(cls)) {
        continue;
      }

      var isExplicitDialog =
        (tag === 'DIALOG' && Boolean(el.open || (el.hasAttribute && el.hasAttribute('open')))) ||
        role === 'dialog' ||
        role === 'alertdialog' ||
        ariaModal === 'true';

      // 零回流快速初筛 2：仅读自身 computedStyle，隐藏元素与非 fixed 非 dialog 元素直接跳过（0 次 getBoundingClientRect）
      var style = window.getComputedStyle(el);
      if (!style || style.display === 'none' || style.visibility === 'hidden') {
        continue;
      }
      var op = parseFloat(style.opacity);
      if (!isNaN(op) && op <= 0.05) {
        continue;
      }
      if (!isExplicitDialog && style.position !== 'fixed') {
        continue;
      }
      var zIndex = parseZIndex(style);
      if (!isExplicitDialog && zIndex < 10) {
        continue;
      }

      if (isAppRootCandidate(el, isExplicitDialog)) {
        continue;
      }

      // 仅对确为显式 dialog 或 position:fixed（zIndex >= 10）的极少数节点执行包围盒测量与祖先回溯
      var vis = isModalCandidateVisible(el, vw, vh, style);
      if (!vis) continue;

      var rect = vis.rect;
      var isMatched = false;
      var priority = 0;

      // 条件 1：原生 <dialog open> 或可见的 [role="dialog"] / [aria-modal="true"]
      if (isExplicitDialog) {
        isMatched = true;
        priority = 3;
      } else if (style.position === 'fixed') {
        var coversLargeViewport = vw > 0 && vh > 0 && rect.width >= vw * 0.6 && rect.height >= vh * 0.6;
        // 条件 2：可见的 position:fixed 全屏/大面积遮罩层
        if (coversLargeViewport && zIndex >= 10) {
          if ((hasModalBackdropBackground(style) || hasModalSemanticHint(el)) && hasModalCardOrCloseButton(el, rect)) {
            isMatched = true;
            priority = 2;
          }
        }
        // 条件 3：可见的 position:fixed 居中/悬浮卡片（排除通栏细条顶栏/底栏与贴边窄侧栏）
        if (!isMatched && zIndex >= 40 && rect.width >= 220 && rect.height >= 120 && rect.height > 110) {
          var right = typeof rect.right === 'number' ? rect.right : (rect.left + rect.width);
          var isNarrowEdgeSidebar = vw > 0 && rect.width <= 320 && (rect.left <= 4 || right >= vw - 4);
          var isFullScreenShell = vw > 0 && vh > 0 && rect.width >= vw * 0.92 && rect.height >= vh * 0.92;
          if (!isNarrowEdgeSidebar && (!isFullScreenShell || hasModalBackdropBackground(style) || hasModalSemanticHint(el))) {
            if (hasModalCardOrCloseButton(el, rect)) {
              isMatched = true;
              priority = 1;
            }
          }
        }
      }

      if (isMatched) {
        matched.push({
          el: el,
          rect: rect,
          zIndex: zIndex,
          priority: priority,
          order: orderOffset + i
        });
      }
    }
  }

  function detectActiveModalOverlay() {
    var docEl = document.documentElement;
    var vw = window.innerWidth || (docEl ? docEl.clientWidth : 0) || 0;
    var vh = window.innerHeight || (docEl ? docEl.clientHeight : 0) || 0;
    var seen = typeof Set === 'function' ? new Set() : null;
    var matched = [];

    // 阶段 1：优先扫描语义选择器，命中弹窗时直接跳过 body 200 节点兜底 BFS
    var semanticCandidates = collectSemanticModalCandidates(seen);
    evaluateModalCandidates(semanticCandidates, vw, vh, matched, 0);

    // 阶段 2：仅当语义选择器未命中任何弹窗时，才兜底扫描 body 顶层 3 层节点
    if (matched.length === 0) {
      var fallbackCandidates = collectBodyFallbackModalCandidates(seen);
      evaluateModalCandidates(fallbackCandidates, vw, vh, matched, semanticCandidates.length);
    }

    if (matched.length === 0) {
      return null;
    }

    // 合并父子嵌套弹窗（如外层 backdrop 包裹内层 [role="dialog"] 卡片）
    var roots = [];
    for (var m = 0; m < matched.length; m++) {
      var item = matched[m];
      var containedByOther = null;
      for (var n = 0; n < matched.length; n++) {
        if (m === n) continue;
        var other = matched[n];
        if (other.el.contains && other.el.contains(item.el)) {
          containedByOther = other;
          break;
        }
      }
      if (!containedByOther) {
        var innerDialog = null;
        var effectiveZ = item.zIndex;
        var effectivePriority = item.priority;
        for (var c = 0; c < matched.length; c++) {
          if (m === c) continue;
          var desc = matched[c];
          if (item.el.contains && item.el.contains(desc.el)) {
            if (desc.zIndex > effectiveZ) effectiveZ = desc.zIndex;
            if (desc.priority > effectivePriority) effectivePriority = desc.priority;
            if (!innerDialog || desc.priority >= innerDialog.priority) {
              innerDialog = desc;
            }
          }
        }
        var cardEl = innerDialog ? innerDialog.el : findInnerModalCard(item.el, item.rect, vw, vh);
        roots.push({
          overlayEl: item.el,
          cardEl: cardEl,
          zIndex: effectiveZ,
          priority: effectivePriority,
          order: item.order
        });
      }
    }

    // 选择视觉最顶层的活动弹窗（优先高 zIndex，其次后插入 DOM）
    roots.sort(function (a, b) {
      if (b.zIndex !== a.zIndex) return b.zIndex - a.zIndex;
      if (b.priority !== a.priority) return b.priority - a.priority;
      return b.order - a.order;
    });

    var top = roots[0];
    var identity = extractModalIdentity(top.cardEl, top.overlayEl);
    var scrollEl = findScrollableElementInModal(top.cardEl, top.overlayEl);

    return {
      overlayEl: top.overlayEl,
      cardEl: top.cardEl,
      scrollEl: scrollEl,
      sceneKey: identity.sceneKey,
      sceneTitle: identity.sceneTitle,
      rawSceneId: identity.rawSceneId
    };
  }

  // 分栏课件中固定图、题干、粘性面板和嵌套推演区同时可见。即使当前还没有溢出，也要在落笔时
  // 识别这些独立区域，并在侧栏折叠或分栏滚动时实时同步几何，绝不退化为全局单一滚动容器。
  var scrollRegionElements = Object.create(null);
  var knownScrollRegionElements = Object.create(null);

  function roundCoord(v) {
    return Math.round(Number(v || 0) * 100) / 100;
  }

  function findMainContentRoot() {
    var mainEl = document.querySelector('main, [role="main"]');
    if (mainEl && isElementVisible(mainEl)) return mainEl;
    var alt = document.querySelector('.main-content, .workspace, .app-main, #main');
    if (alt && isElementVisible(alt)) return alt;
    return document.body || document.documentElement || null;
  }

  function ensureLayoutResizeObserver() {
    if (layoutResizeObserver || typeof ResizeObserver !== 'function') return layoutResizeObserver;
    layoutResizeObserver = new ResizeObserver(function () {
      scheduleScrollEmit(null);
    });
    return layoutResizeObserver;
  }

  function observeLayoutResizeTarget(el) {
    if (!el || el.nodeType !== 1) return;
    var ro = ensureLayoutResizeObserver();
    if (!ro) return;
    if (observedResizeTargets) {
      if (observedResizeTargets.has(el)) return;
      observedResizeTargets.add(el);
    } else if (observedResizeList.indexOf(el) !== -1) {
      return;
    }
    observedResizeList.push(el);
    try { ro.observe(el); } catch (_) {}
  }

  function syncObservedResizeTargets(root, regionNodes) {
    if (typeof ResizeObserver !== 'function') return;
    if (observedResizeList.length > 0 && layoutResizeObserver) {
      var kept = [];
      for (var k = 0; k < observedResizeList.length; k++) {
        var existing = observedResizeList[k];
        if (existing && document.contains(existing)) {
          kept.push(existing);
        } else {
          try { layoutResizeObserver.unobserve(existing); } catch (_) {}
        }
      }
      observedResizeList = kept;
    }
    if (document.body) observeLayoutResizeTarget(document.body);
    if (root && root !== document.body) observeLayoutResizeTarget(root);
    var sidebar = document.querySelector('aside, nav.sidebar, .sidebar, .sidenav, .toc, [class*="sidebar"], [class*="sidenav"], [class*="side-nav"], [class*="left-nav"], [id*="sidebar"]');
    if (sidebar && isNavigationLikeElement(sidebar)) {
      observeLayoutResizeTarget(sidebar);
      if (sidebar.parentElement && sidebar.parentElement !== document.body) {
        observeLayoutResizeTarget(sidebar.parentElement);
      }
    }
    if (regionNodes) {
      for (var i = 0; i < regionNodes.length; i++) {
        observeLayoutResizeTarget(regionNodes[i]);
      }
    }
  }

  function isRegionExcludedChrome(el, root) {
    if (!el || el.nodeType !== 1) return true;
    if (el === root) return false;
    if (el.hasAttribute && el.hasAttribute('data-ink-scroll-region')) return false;
    if (isNavigationLikeElement(el)) return true;
    var tag = el.tagName ? el.tagName.toUpperCase() : '';
    if (tag === 'HEADER' || tag === 'FOOTER' || tag === 'NAV') return true;
    if (el.closest && el.closest('header.topbar, header.site-header, footer')) return true;
    return false;
  }

  function computeVisibleRectWithinClippingAncestors(el, rect, vw, vh) {
    if (!rect || rect.width < 40 || rect.height < 16) return null;
    if (rect.bottom <= 0 || rect.top >= vh || rect.right <= 0 || rect.left >= vw) return null;
    var visLeft = Math.max(0, rect.left);
    var visTop = Math.max(0, rect.top);
    var visRight = Math.min(vw, rect.right);
    var visBottom = Math.min(vh, rect.bottom);
    if (visRight - visLeft <= 2 || visBottom - visTop <= 2) return null;
    var ownStyle = window.getComputedStyle(el);
    if (ownStyle && ownStyle.position === 'fixed') {
      return { left: visLeft, top: visTop, right: visRight, bottom: visBottom };
    }
    var cur = el.parentElement;
    var guard = 0;
    while (cur && cur.nodeType === 1 && cur !== document.documentElement && guard < 24) {
      var st = window.getComputedStyle(cur);
      if (st) {
        var clipX = /^(hidden|auto|scroll|clip|overlay)$/.test(st.overflowX);
        var clipY = /^(hidden|auto|scroll|clip|overlay)$/.test(st.overflowY);
        if (clipX || clipY) {
          var cr = cur.getBoundingClientRect();
          if (clipX) {
            visLeft = Math.max(visLeft, cr.left);
            visRight = Math.min(visRight, cr.right);
          }
          if (clipY) {
            visTop = Math.max(visTop, cr.top);
            visBottom = Math.min(visBottom, cr.bottom);
          }
          if (visRight - visLeft <= 2 || visBottom - visTop <= 2) return null;
        }
      }
      cur = cur.parentElement;
      guard++;
    }
    return { left: visLeft, top: visTop, right: visRight, bottom: visBottom };
  }

  function getDomDepth(el) {
    var d = 0;
    var cur = el;
    while (cur && cur.nodeType === 1 && cur !== document.body && d < 64) {
      d++;
      cur = cur.parentElement;
    }
    return d;
  }

  function getEffectiveRegionZIndex(el, root) {
    var maxZ = 0;
    var cur = el;
    var guard = 0;
    while (cur && cur.nodeType === 1 && cur !== document.documentElement && guard < 24) {
      var st = window.getComputedStyle(cur);
      var z = parseZIndex(st);
      if (z > maxZ) maxZ = z;
      if (cur === root) break;
      cur = cur.parentElement;
      guard++;
    }
    return maxZ;
  }

  function findHorizontalSplitMatch(el, elRect, root, vw, vh) {
    for (var p = el; p && p !== root && p.parentElement; p = p.parentElement) {
      var pr = p === el ? elRect : p.getBoundingClientRect();
      if (!pr || pr.width < 40 || pr.height < 16) continue;
      var siblings = p.parentElement.children;
      var matchedSiblings = [];
      for (var j = 0; j < siblings.length; j++) {
        var other = siblings[j];
        if (other === p || isRegionExcludedChrome(other, root) || !isElementVisible(other)) continue;
        var s = other.getBoundingClientRect();
        if (s.width < Math.max(80, vw * 0.15) || s.height < 40) continue;
        if (s.bottom <= 0 || s.top >= vh || s.right <= 0 || s.left >= vw) continue;
        if ((s.right <= pr.left + 4 || s.left >= pr.right - 4) &&
            Math.min(s.bottom, pr.bottom) - Math.max(s.top, pr.top) > 16) {
          matchedSiblings.push({ el: other, rect: s });
        }
      }
      if (matchedSiblings.length > 0) {
        return { selfBranch: p, selfRect: pr, siblings: matchedSiblings };
      }
    }
    return null;
  }

  function hasCoveringSelectedDescendant(containerEl, containerRect, selectedList) {
    var containerArea = Math.max(1, containerRect.width * containerRect.height);
    for (var i = 0; i < selectedList.length; i++) {
      var item = selectedList[i];
      if (item.el === containerEl) return true;
      if (containerEl.contains && containerEl.contains(item.el)) {
        var itemArea = item.rect.width * item.rect.height;
        if (itemArea >= containerArea * 0.90) {
          return true;
        }
      }
    }
    return false;
  }

  function collectScrollRegions(vw, vh) {
    scrollRegionElements = Object.create(null);
    var slide = activeSlideElement();
    var root = slide || findMainContentRoot();
    if (!root) {
      syncObservedResizeTargets(null, null);
      return [];
    }

    var candidates = root.querySelectorAll('div, section, article, aside, main, ul, ol, [data-ink-scroll-region]');
    var primaryPool = [];
    for (var i = 0; i < candidates.length; i++) {
      var el = candidates[i];
      if (isNonScrollableMediaOrCanvas(el) || isRegionExcludedChrome(el, root) || !isElementVisible(el)) continue;
      var css = window.getComputedStyle(el);
      if (!css) continue;
      var isExplicit = Boolean(el.matches && el.matches('[data-ink-scroll-region], .problem-sticky-zone'));
      var allowsY = /^(auto|scroll|overlay)$/.test(css.overflowY);
      var allowsX = /^(auto|scroll|overlay)$/.test(css.overflowX);
      var canScrollY = allowsY && (el.scrollHeight > el.clientHeight + 4);
      var canScrollX = allowsX && (el.scrollWidth > el.clientWidth + 4);
      var isSticky = css.position === 'sticky' || css.position === '-webkit-sticky';
      // 保留显式声明区、真实可滚动容器（> 4px 溢出）及水平分栏/粘性潜在候选；
      // 非分栏的孤立不可滚动卡片会在下方筛选阶段被剔除，动态 <canvas>/媒体节点已在入口过滤。
      if (!isExplicit && !allowsY && !canScrollX && !isSticky) continue;
      var r = el.getBoundingClientRect();
      if (!computeVisibleRectWithinClippingAncestors(el, r, vw, vh)) continue;
      if (!isExplicit && r.height < 40) continue;
      primaryPool.push({
        el: el,
        rect: r,
        css: css,
        isExplicit: isExplicit,
        allowsY: allowsY,
        canScrollY: canScrollY,
        canScrollX: canScrollX,
        isSticky: isSticky,
        splitMatch: null,
        scrollableAncestor: null,
        isStandaloneFullScreen: r.width >= vw * 0.82 && r.height >= vh * 0.72
      });
    }

    // 检查每个候选元素的分栏兄弟与嵌套滚动祖先
    var verticalScrollers = [];
    for (var p = 0; p < primaryPool.length; p++) {
      var cand = primaryPool[p];
      cand.splitMatch = findHorizontalSplitMatch(cand.el, cand.rect, root, vw, vh);
      if (cand.canScrollY || cand.isExplicit) {
        verticalScrollers.push(cand);
      }
      var candArea = Math.max(1, cand.rect.width * cand.rect.height);
      var anc = cand.el.parentElement;
      while (anc && anc.nodeType === 1 && anc !== document.body && anc !== document.documentElement) {
        if (!isRegionExcludedChrome(anc, root) && isElementVisible(anc)) {
          var ancCss = window.getComputedStyle(anc);
          var ancAllowsY = ancCss && /^(auto|scroll|overlay)$/.test(ancCss.overflowY);
          var ancCanScroll = isScrollableElement(anc);
          if (ancAllowsY || ancCanScroll) {
            var ar = anc.getBoundingClientRect();
            var ancArea = Math.max(1, ar.width * ar.height);
            if (candArea < ancArea * 0.90 || (cand.canScrollY && ancCanScroll)) {
              cand.scrollableAncestor = { el: anc, rect: ar };
              break;
            }
          }
        }
        if (anc === root) break;
        anc = anc.parentElement;
      }
    }

    // 检查是否存在上下堆叠的多个互不包含独立滚动区（如上题干滚动 + 下解析滚动）
    var hasMultiDisjointScrollers = false;
    for (var a = 0; a < verticalScrollers.length && !hasMultiDisjointScrollers; a++) {
      for (var b = a + 1; b < verticalScrollers.length; b++) {
        var elA = verticalScrollers[a].el;
        var elB = verticalScrollers[b].el;
        if (!elA.contains(elB) && !elB.contains(elA)) {
          hasMultiDisjointScrollers = true;
          break;
        }
      }
    }

    var selectedSet = typeof Set === 'function' ? new Set() : null;
    var selectedEntries = [];
    var splitSources = [];

    function addRegionElement(node, nodeRect) {
      if (!node || node.nodeType !== 1) return false;
      if (selectedSet) {
        if (selectedSet.has(node)) return false;
        selectedSet.add(node);
      } else {
        for (var q = 0; q < selectedEntries.length; q++) {
          if (selectedEntries[q].el === node) return false;
        }
      }
      var rect = nodeRect || node.getBoundingClientRect();
      var vis = computeVisibleRectWithinClippingAncestors(node, rect, vw, vh);
      if (!vis) return false;
      selectedEntries.push({
        el: node,
        rect: rect,
        vis: vis,
        depth: getDomDepth(node),
        zIndex: getEffectiveRegionZIndex(node, root),
        area: Math.max(1, (vis.right - vis.left) * (vis.bottom - vis.top)),
        domOrder: selectedEntries.length
      });
      return true;
    }

    for (var c = 0; c < primaryPool.length; c++) {
      var item = primaryPool[c];
      var include = false;
      if (item.isExplicit) {
        include = true;
      } else if (item.splitMatch) {
        include = true;
      } else if (slide && (item.canScrollY || item.canScrollX) && !item.isStandaloneFullScreen) {
        include = true;
      } else if (item.scrollableAncestor && (item.canScrollY || item.canScrollX) && !item.isStandaloneFullScreen) {
        include = true;
      } else if (hasMultiDisjointScrollers && (item.canScrollY || item.isExplicit)) {
        include = true;
      }
      if (!include) continue;

      addRegionElement(item.el, item.rect);
      if (item.splitMatch) {
        splitSources.push(item);
      }
      // 嵌套滚动场景：同时把外层可滚动祖先纳入，排序后内层永远优先于外层
      if (item.scrollableAncestor) {
        addRegionElement(item.scrollableAncestor.el, item.scrollableAncestor.rect);
      }
    }

    // 补采并排分栏中的兄弟栏：保留真实可滚动栏及与可滚栏并列的固定视觉/结构面板（如 .visual-panel / <aside> / <section> / sticky 栏），
    // 同时严格过滤裸 <canvas>/<svg>/媒体节点与孤立小卡片，避免书写期微抖动与误裁切。
    function isEligibleSplitSiblingPane(el, rect) {
      if (!el || el.nodeType !== 1 || isNonScrollableMediaOrCanvas(el)) return false;
      if (isScrollableElement(el)) return true;
      if (!rect || rect.width < 100 || rect.height < 80) return false;
      var tag = String(el.tagName || '').toUpperCase();
      if (!/^(ASIDE|SECTION|MAIN|ARTICLE|DIV)$/.test(tag)) return false;
      var st = window.getComputedStyle(el);
      if (!st) return false;
      var isSticky = st.position === 'sticky' || st.position === '-webkit-sticky';
      var isClippedPane = /^(hidden|clip)$/.test(st.overflowY) || /^(hidden|clip)$/.test(st.overflowX);
      var isSemanticPanel = tag === 'ASIDE' || tag === 'SECTION' || tag === 'MAIN' || tag === 'ARTICLE' ||
        Boolean(el.matches && el.matches('.visual-panel, [role="region"], [data-ink-scroll-region]'));
      var isMajorColumn = rect.width >= Math.max(120, vw * 0.2) && rect.height >= Math.min(vh * 0.4, 200);
      return isSticky || isSemanticPanel || isMajorColumn || (isClippedPane && rect.height >= Math.min(vh * 0.4, 200));
    }

    for (var sIdx = 0; sIdx < splitSources.length; sIdx++) {
      var src = splitSources[sIdx];
      var match = src.splitMatch;
      for (var sibIdx = 0; sibIdx < match.siblings.length; sibIdx++) {
        var sib = match.siblings[sibIdx];
        if (!isEligibleSplitSiblingPane(sib.el, sib.rect)) continue;
        if (!hasCoveringSelectedDescendant(sib.el, sib.rect, selectedEntries)) {
          addRegionElement(sib.el, sib.rect);
        }
      }
      if (match.selfBranch && match.selfBranch !== src.el &&
          isEligibleSplitSiblingPane(match.selfBranch, match.selfRect) &&
          !hasCoveringSelectedDescendant(match.selfBranch, match.selfRect, selectedEntries)) {
        addRegionElement(match.selfBranch, match.selfRect);
      }
    }

    // 若已存在内部分栏/嵌套区域且 root 自身也是独立可滚动容器，则将其作为最外层兜底 region
    if (selectedEntries.length > 0 && root !== document.body && root !== document.documentElement && isScrollableElement(root)) {
      var rootRect = root.getBoundingClientRect();
      if (!hasCoveringSelectedDescendant(root, rootRect, selectedEntries)) {
        addRegionElement(root, rootRect);
      }
    }

    // 严格按最内层优先排序：高 z-index 优先 -> DOM 更深优先 -> 面积更小优先 -> DOM 顺序稳定兜底
    selectedEntries.sort(function (left, right) {
      if (right.zIndex !== left.zIndex) return right.zIndex - left.zIndex;
      if (right.depth !== left.depth) return right.depth - left.depth;
      if (Math.abs(left.area - right.area) > 1) return left.area - right.area;
      return left.domOrder - right.domOrder;
    });

    var regions = [];
    var regionNodes = [];
    var visibleIds = Object.create(null);
    var winScrollX = Number(window.scrollX || window.pageXOffset || 0);
    var winScrollY = Number(window.scrollY || window.pageYOffset || 0);
    for (var k = 0; k < selectedEntries.length; k++) {
      var entry = selectedEntries[k];
      var vis = entry.vis;
      var cid = getStableContainerId(entry.el);
      scrollRegionElements[cid] = entry.el;
      knownScrollRegionElements[cid] = entry.el;
      visibleIds[cid] = true;
      regionNodes.push(entry.el);
      var effectiveScrollX = (entry.el.scrollLeft || 0) + (vis.left - entry.rect.left);
      var effectiveScrollY = (entry.el.scrollTop || 0) + (vis.top - entry.rect.top);
      regions.push({
        containerId: cid,
        containerRect: {
          x: roundCoord(vis.left + winScrollX),
          y: roundCoord(vis.top + winScrollY),
          width: roundCoord(vis.right - vis.left),
          height: roundCoord(vis.bottom - vis.top)
        },
        scrollX: roundCoord(effectiveScrollX),
        scrollY: roundCoord(effectiveScrollY),
        isHidden: false
      });
    }

    // 对曾经注册过但当前明确被隐藏（display:none / visibility:hidden / hidden / 零尺寸）的容器附带 isHidden: true
    var knownKeys = Object.keys(knownScrollRegionElements);
    for (var h = 0; h < knownKeys.length; h++) {
      var knownId = knownKeys[h];
      if (visibleIds[knownId]) continue;
      var prevEl = knownScrollRegionElements[knownId];
      if (!prevEl || !document.contains(prevEl)) {
        delete knownScrollRegionElements[knownId];
        continue;
      }
      if (!isElementVisible(prevEl)) {
        regions.push({
          containerId: knownId,
          containerRect: { x: 0, y: 0, width: 0, height: 0 },
          scrollX: 0,
          scrollY: 0,
          isHidden: true
        });
      }
    }

    syncObservedResizeTargets(root, regionNodes);
    return regions;
  }

  window.__inkBridgeResolveScrollRegion = function (id) {
    var cached = scrollRegionElements[id];
    if (cached && document.contains(cached) && isElementVisible(cached)) return cached;
    collectScrollRegions(window.innerWidth, window.innerHeight);
    return scrollRegionElements[id] || null;
  };

  function collectViewportState(preferredTarget, activeModalOpt) {
    var docEl = document.documentElement;
    var body = document.body;
    var zoom = computeZoom();
    var vw = window.innerWidth || (docEl ? docEl.clientWidth : 0);
    var vh = window.innerHeight || (docEl ? docEl.clientHeight : 0);

    var activeModal = activeModalOpt === undefined ? detectActiveModalOverlay() : activeModalOpt;
    if (activeModal) {
      var modalTarget = null;
      if (preferredTarget && preferredTarget.nodeType === 1 && activeModal.overlayEl && activeModal.overlayEl.contains && activeModal.overlayEl.contains(preferredTarget) && isScrollableElement(preferredTarget)) {
        modalTarget = preferredTarget;
      } else if (activeModal.scrollEl) {
        modalTarget = activeModal.scrollEl;
      } else {
        modalTarget = activeModal.cardEl || activeModal.overlayEl;
      }
      if (modalTarget && modalTarget.getBoundingClientRect) {
        var mRect = modalTarget.getBoundingClientRect();
        return {
          scrollX: Number(modalTarget.scrollLeft || 0),
          scrollY: Number(modalTarget.scrollTop || 0),
          containerId: getStableContainerId(modalTarget),
          containerRect: {
            x: Number((mRect.left || 0) + (window.scrollX || 0)),
            y: Number((mRect.top || 0) + (window.scrollY || 0)),
            width: Number(mRect.width || 0),
            height: Number(mRect.height || 0)
          },
          contentWidth: Number(modalTarget.scrollWidth || mRect.width || 0),
          contentHeight: Number(modalTarget.scrollHeight || mRect.height || 0),
          zoom: zoom,
          isDocumentScroll: false,
          viewportWidth: vw,
          viewportHeight: vh
        };
      }
    }

    var regions = collectScrollRegions(vw, vh);
    if (regions.length) activeScrollElement = null;
    var target = regions.length ? null : (preferredTarget || activeScrollElement);
    if (target && (target === document || target === window || target === docEl || target === body)) {
      target = null;
    }
    if (target && (!document.contains(target) || !isElementVisible(target))) {
      target = null;
      activeScrollElement = null;
    }

    if (!target && !regions.length && !isDocumentScrollable()) {
      target = findPrimaryInternalScrollContainer();
      if (target) {
        activeScrollElement = target;
      }
    }

    if (target) {
      var rect = target.getBoundingClientRect();
      return {
        scrollX: Number(target.scrollLeft || 0),
        scrollY: Number(target.scrollTop || 0),
        containerId: getStableContainerId(target),
        containerRect: {
          x: Number((rect.left || 0) + (window.scrollX || 0)),
          y: Number((rect.top || 0) + (window.scrollY || 0)),
          width: Number(rect.width || 0),
          height: Number(rect.height || 0)
        },
        contentWidth: Number(target.scrollWidth || rect.width || 0),
        contentHeight: Number(target.scrollHeight || rect.height || 0),
        zoom: zoom,
        isDocumentScroll: false,
        viewportWidth: vw,
        viewportHeight: vh
      };
    }

    var contentW = Math.max(
      docEl ? docEl.scrollWidth : 0,
      body ? body.scrollWidth : 0,
      vw
    );
    var contentH = Math.max(
      docEl ? docEl.scrollHeight : 0,
      body ? body.scrollHeight : 0,
      vh
    );
    return {
      scrollX: Number(window.scrollX || window.pageXOffset || (docEl ? docEl.scrollLeft : 0) || 0),
      scrollY: Number(window.scrollY || window.pageYOffset || (docEl ? docEl.scrollTop : 0) || 0),
      containerId: 'document',
      containerRect: { x: 0, y: 0, width: vw, height: vh },
      contentWidth: Number(contentW),
      contentHeight: Number(contentH),
      zoom: zoom,
      isDocumentScroll: true,
      scrollRegions: regions,
      viewportWidth: vw,
      viewportHeight: vh
    };
  }

  // 整页课件以当前幻灯片为锚。只检查舞台直属页，避开题目内部的选项、轮播和目录。
  var activeSlideSelector = '.slide.is-active[data-slide-index], .slide.is-active[data-slide], ' +
    '.slide.active[data-slide-index], .slide.active[data-slide]';

  function activeSlideElement() {
    var candidates = document.querySelectorAll(activeSlideSelector);
    for (var i = 0; i < candidates.length; i++) {
      var slide = candidates[i];
      var deck = slide.parentElement;
      if (!deck || !deck.matches('main, [role="main"], .deck, .deck-viewport, .slides, .slides-container')) continue;
      if (!isElementVisible(slide) || isNavigationLikeElement(slide)) continue;
      var rawId = (slide.getAttribute('data-slide-index') || slide.getAttribute('data-slide') || '').trim();
      if (rawId) return slide;
    }
    return null;
  }

  function detectActiveSlide() {
    var slide = activeSlideElement();
    if (slide) {
      var deck = slide.parentElement;
      var rawId = (slide.getAttribute('data-slide-index') || slide.getAttribute('data-slide') || '').trim();
      // 页码与标题仅供展示。例题、练习可以同名，同一页也会分步揭示或重置。
      var pages = deck.querySelectorAll(':scope > .slide');
      var pageNumber = Array.prototype.indexOf.call(pages, slide) + 1;
      var heading = slide.querySelector('h1, h2, .tag-topic, .slide-title, [role="heading"]');
      var title = safeTrim(heading && heading.textContent) || safeTrim(slide.getAttribute('data-pace'));
      return {
        sceneKey: 'slide:' + encodeURIComponent(rawId),
        sceneTitle: '第 ' + pageNumber + ' 页' + (title ? ' · ' + title : ''),
        sceneSource: 'slide',
        rawSceneId: rawId,
        // 历史文档键或标题键可能混合多页笔迹，保留原图层，不能自动归到某一页。
        legacySceneKey: null
      };
    }
    return null;
  }

  function findFirstVisibleHeading() {
    var roots = [];
    var visibleStage = document.querySelector('.stage:not([hidden]), [data-stage]:not([hidden])');
    if (visibleStage && isElementVisible(visibleStage)) roots.push(visibleStage);
    var mainEl = document.querySelector('main, [role="main"], .stage-scroll, .main-container');
    if (mainEl && isElementVisible(mainEl)) roots.push(mainEl);
    if (document.body) roots.push(document.body);

    for (var r = 0; r < roots.length; r++) {
      var headings = roots[r].querySelectorAll('h1, h2, h3, [role="heading"], .stage-heading, .problem-title');
      for (var i = 0; i < headings.length; i++) {
        var h = headings[i];
        if (!isElementVisible(h)) continue;
        if (roots[r] === document.body && h.closest && h.closest('header.topbar, header.site-header, nav, aside, .sidebar')) {
          continue;
        }
        var txt = safeTrim(h.textContent);
        if (txt) return txt;
      }
    }
    return '';
  }

  function isNonSceneControlElement(el) {
    if (!el || el.nodeType !== 1) return true;
    var role = el.getAttribute ? (el.getAttribute('role') || '').toLowerCase() : '';
    if (role === 'tab') return false;
    var idAndClass = ((el.id || '') + ' ' + (typeof el.className === 'string' ? el.className : '')).toLowerCase();
    if (/\b(collapse|toggle-sidebar|sidebar-toggle|menu-toggle|drawer-toggle|theme-toggle|dark-mode|fullscreen|zoom|font-size|btn-control|tool-btn|opt-btn|option|choice|preset|filter|playback|reset|reveal)\b/.test(idAndClass)) {
      return true;
    }
    if (el.attributes) {
      for (var i = 0; i < el.attributes.length; i++) {
        var attrName = el.attributes[i].name;
        if (/^data-(preset|opt|option|choice|filter|val|action|tool|zoom|theme|speed|play)/i.test(attrName)) {
          return true;
        }
      }
    }
    var label = safeTrim(el.textContent || '');
    if (/^(上一步|下一步|逐步揭示|逐步推演|重置|重置本题|重置高亮|清空|展开|收起|折叠|目录|展开目录|收起目录|折叠目录|播放|暂停|演示|提示|查看答案|隐藏答案|全屏|退出全屏|放大|缩小|全部|筛选|过滤|浅色|深色|夜间|自动|手动|a\+|a-|a＋|a－)$/i.test(label)) {
      return true;
    }
    if (/^(一键配平|测试\s*[a-z]\s*=|区间\s*\d|拐点|临界|违背反例)/i.test(label)) {
      return true;
    }
    return false;
  }

  function isElementInInactiveStage(el) {
    if (!el || !el.closest) return false;
    var stage = el.closest('.stage, [data-stage], [role="tabpanel"], .slide');
    if (!stage) return false;
    if (stage.hidden || stage.getAttribute('aria-hidden') === 'true') return true;
    var st = window.getComputedStyle(stage);
    return !st || st.display === 'none' || st.visibility === 'hidden';
  }

  function buildPrimaryNavToken(el, isHighPriority) {
    var text = safeTrim(el.textContent);
    var dataIdx = el.getAttribute('data-index') || el.getAttribute('data-step') || el.getAttribute('data-id') || '';
    var parentSec = el.closest ? el.closest('[data-section]') : null;
    var secAttr = parentSec ? (parentSec.getAttribute('data-section') || '') : '';
    var idToken = el.getAttribute('data-scene') || el.getAttribute('data-tab') || el.id || '';
    if (isHighPriority) {
      if (text || dataIdx || secAttr) {
        var parts = [];
        if (secAttr) parts.push(secAttr);
        if (dataIdx) parts.push(dataIdx);
        if (text) parts.push(text);
        return { el: el, key: parts.join('/'), title: text || secAttr, isHighPriority: true };
      }
      if (idToken) {
        return { el: el, key: idToken, title: idToken, isHighPriority: true };
      }
      return null;
    }
    if (text || idToken) {
      return { el: el, key: text || idToken, title: text || idToken, isHighPriority: false };
    }
    return null;
  }

  function findPrimaryNavContainer(el) {
    if (!el || !el.closest) return null;
    var nav = el.closest('nav, [role="navigation"], .sidebar, .sidenav, [class*="sidebar"], [class*="sidenav"], [class*="side-nav"], [class*="left-nav"], .toc, .question-nav, header.site-header, header.topbar');
    if (nav) return nav;
    var aside = el.closest('aside');
    if (aside && isNavigationAside(aside)) return aside;
    return null;
  }

  function queryPrimaryNavInScope(scope, requireVisible) {
    if (!scope || !scope.querySelectorAll) return null;
    var highSelectors = [
      '[aria-current="step"]',
      '[aria-current="page"]',
      '[aria-current="true"]',
      '[aria-current="location"]',
      '[role="tab"][aria-selected="true"]',
      '[aria-selected="true"]'
    ];
    for (var i = 0; i < highSelectors.length; i++) {
      var list = scope.querySelectorAll(highSelectors[i]);
      for (var j = 0; j < list.length; j++) {
        var el = list[j];
        if (requireVisible && !isElementVisible(el)) continue;
        if (!requireVisible && (el.hidden || isElementInInactiveStage(el))) continue;
        if (isNonSceneControlElement(el)) continue;
        var tok = buildPrimaryNavToken(el, true);
        if (tok) return tok;
      }
    }

    var activeSelectors = [
      '.is-active',
      '.active',
      '[aria-pressed="true"]',
      '.section-nav.current > .section-button',
      '.current > button',
      '.current > a'
    ];
    for (var m = 0; m < activeSelectors.length; m++) {
      var items = scope.querySelectorAll(activeSelectors[m]);
      for (var n = 0; n < items.length; n++) {
        var btn = items[n];
        if (requireVisible && !isElementVisible(btn)) continue;
        if (!requireVisible && (btn.hidden || isElementInInactiveStage(btn))) continue;
        if (isNonSceneControlElement(btn)) continue;
        // 避免命中包含整个列表的外层容器，只选叶子或单个导航条目
        if (btn.querySelector && btn.querySelector('.active, .is-active, [aria-current], [aria-selected="true"]')) continue;
        var navTok = buildPrimaryNavToken(btn, false);
        if (navTok) return navTok;
      }
    }
    return null;
  }

  function extractPrimaryNavigationToken() {
    var mainEl = document.querySelector('main, [role="main"]');
    // 1. 优先从主内容区外部的侧栏目录 / 顶栏主导航容器读取激活项（确保 main 内的 <nav class="sub-tabs"> 留给页内子标签识别）
    var sidebarAndTopNav = document.querySelectorAll(
      '.sidebar, .sidenav, [class*="sidebar"], [class*="sidenav"], [class*="side-nav"], [class*="left-nav"], [id*="sidebar"], ' +
      '.toc, .question-nav, aside, nav, [role="navigation"], header.site-header, header.topbar'
    );
    var outerContainers = [];
    var innerNavContainers = [];
    var seenNav = typeof Set === 'function' ? new Set() : null;
    for (var i = 0; i < sidebarAndTopNav.length; i++) {
      var c = sidebarAndTopNav[i];
      if (seenNav) {
        if (seenNav.has(c)) continue;
        seenNav.add(c);
      }
      if (c.tagName && c.tagName.toUpperCase() === 'ASIDE' && !isNavigationAside(c)) continue;
      var insideMain = Boolean(mainEl && mainEl !== c && mainEl.contains && mainEl.contains(c));
      if (insideMain) {
        innerNavContainers.push(c);
      } else {
        outerContainers.push(c);
      }
    }

    for (var v = 0; v < outerContainers.length; v++) {
      var visibleHit = queryPrimaryNavInScope(outerContainers[v], true);
      if (visibleHit) {
        lastPrimaryNavContainer = findPrimaryNavContainer(visibleHit.el) || outerContainers[v];
        return visibleHit;
      }
    }

    // 2. 折叠目录保护：当侧栏被折叠隐藏（display:none / width:0 / visibility:hidden）时，
    //    仍读取已折叠主目录中的激活章节，防止折叠侧栏触发误切层导致笔迹消失！
    if (lastPrimaryNavContainer && document.contains(lastPrimaryNavContainer)) {
      var cachedHit = queryPrimaryNavInScope(lastPrimaryNavContainer, false);
      if (cachedHit) return cachedHit;
    }
    for (var h = 0; h < outerContainers.length; h++) {
      var collapsedHit = queryPrimaryNavInScope(outerContainers[h], false);
      if (collapsedHit) {
        lastPrimaryNavContainer = outerContainers[h];
        return collapsedHit;
      }
    }

    // 3. 若外部无主导航，再检查位于 main 内部的 <nav> / [role="navigation"]
    for (var iv = 0; iv < innerNavContainers.length; iv++) {
      var innerHit = queryPrimaryNavInScope(innerNavContainers[iv], true);
      if (innerHit) {
        lastPrimaryNavContainer = innerNavContainers[iv];
        return innerHit;
      }
    }

    // 4. 兜底：无显式侧栏/nav 容器时，检查全局 [aria-current]（如步骤导航按钮）
    var globalCurrent = document.querySelectorAll('[aria-current="step"], [aria-current="page"], [aria-current="location"]');
    for (var g = 0; g < globalCurrent.length; g++) {
      var curEl = globalCurrent[g];
      if (!isElementVisible(curEl) || isNonSceneControlElement(curEl)) continue;
      var gTok = buildPrimaryNavToken(curEl, true);
      if (gTok) return gTok;
    }

    return null;
  }

  function isSubTabItemActive(el) {
    if (!el || el.nodeType !== 1) return false;
    if (el.getAttribute('aria-selected') === 'true') return true;
    if (el.getAttribute('aria-pressed') === 'true') return true;
    var ac = el.getAttribute('aria-current');
    if (ac === 'true' || ac === 'page' || ac === 'step' || ac === 'location') return true;
    var cls = typeof el.className === 'string' ? el.className : '';
    return /\b(active|is-active|selected|is-selected|current)\b/.test(cls);
  }

  function isSubTabExcludedContainer(el, group) {
    var targets = [el, group];
    for (var i = 0; i < targets.length; i++) {
      var node = targets[i];
      if (!node || node.nodeType !== 1) continue;
      var role = node.getAttribute ? (node.getAttribute('role') || '').toLowerCase() : '';
      if (role === 'tab' || role === 'tablist') return false;
      var idAndClass = ((node.id || '') + ' ' + (typeof node.className === 'string' ? node.className : '')).toLowerCase();
      if (/\b(preset|filter|toolbar|tool-bar|tool-btn|btn-control|opt-btn|option|options|choice|choices|quiz-opt|answer-opt|step-control|playback|zoom-ctrl|theme-toggle|mode-switch|toggle-group|legend|trace|chip-filter|param-btn|slider-preset|diagram-btn|sim-ctrl|visual-ctrl|controls|actions)\b/.test(idAndClass)) {
        return true;
      }
    }
    var isExplicitTab = (el.getAttribute && el.getAttribute('role') === 'tab') ||
      (group && group.getAttribute && group.getAttribute('role') === 'tablist') ||
      /\b(sub-?tabs?|problem-?tabs?|variant-?tabs?|question-?tabs?|tab-?bar|tab-?list)\b/i.test(((group && group.className) || '') + ' ' + ((group && group.id) || ''));
    if (!isExplicitTab && el.closest && el.closest('.visual-card, .visual-panel, .visual-panel-sticky, .diagram-panel, .figure-panel, .canvas-panel, .chart-panel, .sim-panel, .plot-controls, .graph-controls, .step-card, .preset-btn-row')) {
      return true;
    }
    return false;
  }

  function collectSubTabPeers(el) {
    var parent = el.parentElement;
    if (!parent) return { group: null, peers: [] };
    var group = parent;
    var peers = [];
    if (parent.tagName && parent.tagName.toUpperCase() === 'LI' && parent.parentElement) {
      group = parent.parentElement;
      var lis = group.children;
      for (var i = 0; i < lis.length; i++) {
        var childBtn = lis[i].querySelector('button, a, [role="tab"], [role="button"]');
        if (childBtn && isElementVisible(childBtn)) peers.push(childBtn);
      }
    } else {
      var kids = group.children;
      for (var j = 0; j < kids.length; j++) {
        var k = kids[j];
        if (!isElementVisible(k)) continue;
        var tag = k.tagName ? k.tagName.toUpperCase() : '';
        var role = k.getAttribute ? (k.getAttribute('role') || '').toLowerCase() : '';
        var clickable = tag === 'BUTTON' || tag === 'A' || role === 'tab' || role === 'button' ||
          k.hasAttribute('data-tab') || k.hasAttribute('data-problem') || k.hasAttribute('data-variant') ||
          k.hasAttribute('data-question') || k.hasAttribute('data-subscene') ||
          /\b(tab|tab-item|tab-btn|pill|chip|seg|sub-?tab|subtab|variant|problem)\b/i.test(typeof k.className === 'string' ? k.className : '');
        if (clickable) peers.push(k);
      }
    }
    return { group: group, peers: peers };
  }

  function extractInPageSubTabToken(primaryEl) {
    var contentRoot = findMainContentRoot();
    if (!contentRoot || !contentRoot.querySelectorAll) return null;
    // 兼容两种常见 DOM 布局：子题标签栏在 <main> 内部，或紧邻 <main> 上方（同属右侧工作区容器）
    var searchRoot = contentRoot;
    if (contentRoot !== document.body && contentRoot.parentElement && contentRoot.parentElement !== document.documentElement) {
      searchRoot = contentRoot.parentElement;
    }
    var rootRect = searchRoot.getBoundingClientRect ? searchRoot.getBoundingClientRect() : { top: 0 };

    var tier1Selector = [
      '[role="tab"][aria-selected="true"]',
      '[role="tablist"] > .active',
      '[role="tablist"] > .is-active',
      '[role="tablist"] [aria-selected="true"]',
      '.tabs .active',
      '.tabs .is-active',
      '.sub-tabs .active',
      '.sub-tabs .is-active',
      '.tab-bar .active',
      '.tab-bar .is-active',
      '.tab-list .active',
      '.tab-list .is-active',
      '.problem-tabs .active',
      '.problem-tabs .is-active',
      '.variant-tabs .active',
      '.variant-tabs .is-active',
      '.question-tabs .active',
      '.question-tabs .is-active',
      '.tab.active',
      '.tab.is-active',
      '.sub-tab.active',
      '.sub-tab.is-active',
      '.subtab.active',
      '.subtab.is-active',
      '[class*="tab-bar"] .active',
      '[class*="tab-bar"] .is-active',
      '[class*="subtab"] .active',
      '[class*="subtab"] .is-active',
      '[class*="tabs"] > .active',
      '[class*="tabs"] > .is-active',
      '[class*="tabs"] > button.active',
      '[class*="tabs"] > button.is-active',
      '[class*="tabs"] > a.active',
      '[class*="tabs"] > a.is-active'
    ].join(', ');

    var tier2Selector = [
      'button.active',
      'button.is-active',
      'button[aria-pressed="true"]',
      'button[aria-current="true"]',
      'button[aria-current="page"]',
      'a.active',
      'a.is-active',
      '[role="button"].active',
      '[role="button"].is-active',
      '[role="button"][aria-pressed="true"]',
      '[data-tab].active',
      '[data-tab].is-active',
      '[data-problem].active',
      '[data-problem].is-active',
      '[data-variant].active',
      '[data-variant].is-active',
      '[data-question].active',
      '[data-question].is-active',
      '[data-subscene].active',
      '[data-subscene].is-active'
    ].join(', ');

    var seen = typeof Set === 'function' ? new Set() : null;
    var candidates = [];

    function enqueue(selector, isTier1) {
      var list = searchRoot.querySelectorAll(selector);
      for (var i = 0; i < list.length; i++) {
        var node = list[i];
        if (seen) {
          if (seen.has(node)) continue;
          seen.add(node);
        }
        candidates.push({ el: node, isTier1: isTier1 });
      }
    }

    enqueue(tier1Selector, true);
    enqueue(tier2Selector, false);

    var primaryGroup = primaryEl ? collectSubTabPeers(primaryEl).group : null;
    var primaryContainer = primaryEl ? findPrimaryNavContainer(primaryEl) : null;
    var mainEl = document.querySelector('main, [role="main"]');
    var pedagogicalRe = /(例题|例\s*\d|变式|练习|习题|拓展|巩固|探究|典例|真题|题\s*\d|第\s*[一二三四五六七八九十\d]+\s*[题问讲节]|问\s*\d|解法|方法\s*[一二三\d]|情形\s*[一二三\d]|模块|专题|板块|part\s*\d|case\s*\d|problem\s*\d|example|variant)/i;
    var best = null;

    for (var c = 0; c < candidates.length; c++) {
      var cand = candidates[c];
      var el = cand.el;
      if (el === primaryEl) continue;
      if (primaryContainer && primaryContainer.contains && primaryContainer.contains(el)) continue;
      if (!isElementVisible(el)) continue;
      // 若主导航位于外部侧栏，允许 main 内部的 <nav class="sub-tabs"> 被识别为页内子标签；
      // 其余处于外部导航/侧栏中的元素一律跳过
      var insideMainNavSubtab = Boolean(primaryEl && mainEl && mainEl.contains && mainEl.contains(el) && el.closest && el.closest('nav') && mainEl.contains(el.closest('nav')));
      if (!insideMainNavSubtab && isNavigationLikeElement(el)) continue;
      if (el.closest && el.closest('header.topbar, header.site-header, footer, dialog, [role="dialog"]')) continue;
      if (isNonSceneControlElement(el)) continue;

      var label = safeTrim(el.textContent);
      if (!label || label.length > 48) continue;

      var info = collectSubTabPeers(el);
      var group = info.group;
      var peers = info.peers;
      if (!group || group === primaryGroup) continue;
      if (primaryEl && group.contains && group.contains(primaryEl)) continue;
      if (peers.length < 2 || peers.length > 16) continue;
      if (isSubTabExcludedContainer(el, group)) continue;

      // 严格互斥检验：同组可见按钮中必须恰好只有 1 个处于激活态，排除多选筛选器与独立开关
      var activeCount = 0;
      var optionLikeCount = 0;
      var controlLikeCount = 0;
      var pedagogicalHit = false;
      for (var p = 0; p < peers.length; p++) {
        var peer = peers[p];
        if (isSubTabItemActive(peer)) activeCount++;
        var pText = safeTrim(peer.textContent);
        if (/^[A-F][.．、)）\s]/.test(pText)) optionLikeCount++;
        if (isNonSceneControlElement(peer)) controlLikeCount++;
        if (pedagogicalRe.test(pText)) pedagogicalHit = true;
      }
      if (activeCount !== 1) continue;
      if (optionLikeCount >= 2 || controlLikeCount >= 2) continue;

      var groupIdClass = ((group.id || '') + ' ' + (typeof group.className === 'string' ? group.className : '')).toLowerCase();
      var hasTabSemantic = cand.isTier1 ||
        el.hasAttribute('data-tab') || el.hasAttribute('data-problem') || el.hasAttribute('data-variant') ||
        el.hasAttribute('data-question') || el.hasAttribute('data-subscene') || el.hasAttribute('aria-controls') ||
        /\b(tab|tabs|sub-?tabs?|sub-?nav|switcher|problem-?nav|variant|question-?bar|segmented|pill-?bar)\b/.test(groupIdClass);

      var groupRect = group.getBoundingClientRect ? group.getBoundingClientRect() : { top: 0, height: 0 };
      var isNearTopBand = (groupRect.top - rootRect.top) < 220;
      var isHorizontalRow = true;
      if (peers.length >= 2) {
        var r0 = peers[0].getBoundingClientRect();
        var r1 = peers[1].getBoundingClientRect();
        isHorizontalRow = Math.abs(r0.top - r1.top) < Math.max(24, r0.height * 0.75);
      }

      // Tier 2 通用按钮组必须命中教学切题语义、显式标签语义，或位于主区顶部的横向切换条
      if (!cand.isTier1 && !pedagogicalHit && !hasTabSemantic && !(isNearTopBand && isHorizontalRow)) {
        continue;
      }

      var score = (cand.isTier1 ? 40 : 0) + (pedagogicalHit ? 30 : 0) + (hasTabSemantic ? 20 : 0) + (isNearTopBand ? 10 : 0);
      var depth = getDomDepth(group);
      var activeIndex = peers.indexOf(el);
      var idToken = el.getAttribute('data-subscene') || el.getAttribute('data-tab') ||
        el.getAttribute('data-problem') || el.getAttribute('data-variant') ||
        el.getAttribute('data-question') || el.getAttribute('data-id') || '';

      var candidateResult = {
        el: el,
        key: label || idToken,
        title: label || idToken,
        index: activeIndex >= 0 ? activeIndex : 0,
        count: peers.length,
        isExplicitTab: cand.isTier1,
        score: score,
        top: groupRect.top,
        depth: depth
      };

      if (!best ||
          candidateResult.score > best.score ||
          (candidateResult.score === best.score && candidateResult.top < best.top - 4) ||
          (candidateResult.score === best.score && Math.abs(candidateResult.top - best.top) <= 4 && candidateResult.depth < best.depth)) {
        best = candidateResult;
      }
    }

    return best;
  }

  function extractActiveNavigationToken() {
    var primary = extractPrimaryNavigationToken();
    if (primary) return primary;
    var subTab = extractInPageSubTabToken(null);
    if (subTab) {
      return {
        el: subTab.el,
        key: subTab.key,
        title: subTab.title,
        isHighPriority: Boolean(subTab.isExplicitTab)
      };
    }
    return null;
  }

  function formatCompositeSceneTitle(primaryTitle, subTitle) {
    var p = safeTrim(primaryTitle);
    var s = safeTrim(subTitle);
    if (!p) return s;
    if (!s || p === s) return p;
    if (p.indexOf(s) !== -1) return p;
    return p + ' · ' + s;
  }

  function isHashMirroringActiveStage(decodedHash) {
    if (!decodedHash || !document.getElementById) return false;
    var target = document.getElementById(decodedHash);
    if (!target || !isElementVisible(target)) return false;
    if (target.matches) {
      try {
        if (target.matches('.stage, [data-stage], [role="tabpanel"], section, article, main')) {
          return true;
        }
      } catch (_) {}
    } else {
      var tag = target.tagName ? target.tagName.toUpperCase() : '';
      var cls = typeof target.className === 'string' ? target.className : '';
      if (
        tag === 'SECTION' || tag === 'ARTICLE' || tag === 'MAIN' ||
        /\bstage\b/.test(cls) ||
        (target.getAttribute && (target.getAttribute('data-stage') !== null || target.getAttribute('role') === 'tabpanel'))
      ) {
        return true;
      }
    }
    if (target.closest && target.closest('main, [role="main"], .stage, [data-stage], .stage-scroll, .main-container')) {
      return true;
    }
    return false;
  }

  function detectScene(activeModalOpt) {
    // 优先级 0：页面内打开且可见的悬浮卡片 / Modal / Dialog（独立图层隔离底层页面笔迹）
    var activeModal = activeModalOpt === undefined ? detectActiveModalOverlay() : activeModalOpt;
    if (activeModal) {
      return {
        sceneKey: activeModal.sceneKey,
        sceneTitle: activeModal.sceneTitle,
        sceneSource: 'modal',
        rawSceneId: activeModal.rawSceneId,
        legacySceneKey: null
      };
    }

    // 优先级 1：页面显式声明 window.InkBridge.currentSceneId（严格无损唯一映射，禁止折叠分隔符、转小写或截断）
    if (window.InkBridge) {
      var explicit = typeof window.InkBridge.getCurrentSceneId === 'function'
        ? window.InkBridge.getCurrentSceneId()
        : window.InkBridge.currentSceneId;
      if (typeof explicit === 'string' && explicit.trim().length > 0) {
        var rawExplicit = explicit.trim();
        var legacyExplicitSeg = normalizeSceneSegment(rawExplicit);
        return {
          sceneKey: 'explicit:' + encodeURIComponent(rawExplicit),
          sceneTitle: safeTrim(rawExplicit),
          sceneSource: 'explicit',
          rawSceneId: rawExplicit,
          legacySceneKey: legacyExplicitSeg ? ('explicit:' + legacyExplicitSeg) : null
        };
      }
    }

    var activeSlide = detectActiveSlide();
    if (activeSlide) return activeSlide;

    var rawHash = (window.location && window.location.hash) ? window.location.hash.replace(/^#/, '').trim() : '';
    var primaryNav = extractPrimaryNavigationToken();
    var subTab = extractInPageSubTabToken(primaryNav ? primaryNav.el : null);
    var subTabNorm = subTab ? normalizeSceneSegment(subTab.key) : '';
    var heading = findFirstVisibleHeading();

    // 优先级 2：location.hash（无损百分号编码，杜绝 #q/1 与 #q-1 碰撞；若同时存在激活 Tab/页内子题标签，则拼接防冲突；跳过纯无障碍跳过链接）
    var isSkipLinkHash = rawHash === 'main-content' || rawHash === 'content' || rawHash === 'top';
    if (rawHash && !isSkipLinkHash) {
      var decodedHash = decodeURIComponentSafe(rawHash);
      var hashEncoded = encodeURIComponent(rawHash);
      var hashLegacy = normalizeSceneSegment(decodedHash);
      var navToken = primaryNav || (subTab ? { key: subTab.key, title: subTab.title, isHighPriority: Boolean(subTab.isExplicitTab) } : null);
      if (navToken) {
        var navNormWithHash = normalizeSceneSegment(navToken.key);
        // 若 location.hash 仅镜像当前高优先级步骤导航对应的可见主舞台（如 #31a + [aria-current="step"]），
        // 统一输出与首次无 hash 加载完全一致的 nav:... 标准键，并将旧组合键写入 legacySceneKey 供无损迁移
        if (navToken.isHighPriority && navNormWithHash && isHashMirroringActiveStage(decodedHash)) {
          if (primaryNav && subTab && subTabNorm && subTabNorm !== navNormWithHash) {
            return {
              sceneKey: 'nav:' + navNormWithHash + '__tab:' + subTabNorm,
              sceneTitle: formatCompositeSceneTitle(navToken.title || heading || decodedHash || rawHash, subTab.title),
              sceneSource: 'activeNavigation',
              rawSceneId: navToken.key + ' / ' + subTab.key,
              legacySceneKey: subTab.index === 0 ? ('nav:' + navNormWithHash) : null
            };
          }
          return {
            sceneKey: 'nav:' + navNormWithHash,
            sceneTitle: navToken.title || heading || decodedHash || rawHash,
            sceneSource: 'activeNavigation',
            rawSceneId: navToken.key,
            legacySceneKey: navNormWithHash !== hashLegacy
              ? ('hash:' + hashEncoded + '__' + navNormWithHash)
              : ('hash:' + hashEncoded)
          };
        }
        if (navNormWithHash && navNormWithHash !== hashLegacy) {
          var baseHashWithNav = 'hash:' + hashEncoded + '__' + navNormWithHash;
          if (primaryNav && subTab && subTabNorm && subTabNorm !== navNormWithHash && subTabNorm !== hashLegacy) {
            return {
              sceneKey: baseHashWithNav + '__tab:' + subTabNorm,
              sceneTitle: formatCompositeSceneTitle(navToken.title || decodedHash || rawHash, subTab.title),
              sceneSource: 'hash',
              rawSceneId: rawHash + ' / ' + subTab.key,
              legacySceneKey: subTab.index === 0 ? baseHashWithNav : null
            };
          }
          return {
            sceneKey: baseHashWithNav,
            sceneTitle: navToken.title || decodedHash || rawHash,
            sceneSource: 'hash',
            rawSceneId: rawHash,
            legacySceneKey: hashLegacy ? ('hash:' + hashLegacy + '__' + navNormWithHash) : null
          };
        }
      }
      var pureHashKey = 'hash:' + hashEncoded;
      if (subTab && subTabNorm && subTabNorm !== hashLegacy) {
        return {
          sceneKey: pureHashKey + '__tab:' + subTabNorm,
          sceneTitle: formatCompositeSceneTitle(heading || decodedHash || rawHash, subTab.title),
          sceneSource: 'hash',
          rawSceneId: rawHash + ' / ' + subTab.key,
          legacySceneKey: subTab.index === 0 ? pureHashKey : null
        };
      }
      return {
        sceneKey: pureHashKey,
        sceneTitle: heading || decodedHash || rawHash,
        sceneSource: 'hash',
        rawSceneId: rawHash,
        legacySceneKey: hashLegacy ? ('hash:' + hashLegacy) : null
      };
    }

    // 优先级 3：主导航激活项 + 页内子题标签组合（如 侧栏章节 + [例题]/[变式3-1]/[变式3-2]）
    if (primaryNav) {
      var primaryNorm = normalizeSceneSegment(primaryNav.key);
      if (primaryNorm) {
        if (subTab && subTabNorm && subTabNorm !== primaryNorm) {
          return {
            sceneKey: 'nav:' + primaryNorm + '__tab:' + subTabNorm,
            sceneTitle: formatCompositeSceneTitle(primaryNav.title || heading || document.title || '', subTab.title),
            sceneSource: 'activeNavigation',
            rawSceneId: primaryNav.key + ' / ' + subTab.key,
            // 仅同组首个子标签（如[例题]）继承旧单层 nav:<primary> 笔记，切到[变式3-1]/[变式3-2]绝不抢占旧笔记
            legacySceneKey: subTab.index === 0 ? ('nav:' + primaryNorm) : null
          };
        }
        return {
          sceneKey: 'nav:' + primaryNorm,
          sceneTitle: primaryNav.title || heading || document.title || '',
          sceneSource: 'activeNavigation',
          rawSceneId: primaryNav.key,
          legacySceneKey: null
        };
      }
    }

    // 优先级 3.5：无主侧栏导航但主内容区存在页内子题标签切换组
    if (subTab && subTabNorm) {
      var headingSeg = normalizeSceneSegment(heading);
      if (!subTab.isExplicitTab && headingSeg && headingSeg !== subTabNorm) {
        return {
          sceneKey: 'nav:' + headingSeg + '__tab:' + subTabNorm,
          sceneTitle: formatCompositeSceneTitle(heading, subTab.title),
          sceneSource: 'activeNavigation',
          rawSceneId: heading + ' / ' + subTab.key,
          legacySceneKey: subTab.index === 0 ? ('heading:' + headingSeg) : null
        };
      }
      return {
        sceneKey: 'nav:' + subTabNorm,
        sceneTitle: subTab.title || heading || document.title || '',
        sceneSource: 'activeNavigation',
        rawSceneId: subTab.key,
        legacySceneKey: (subTab.index === 0 && headingSeg && headingSeg !== subTabNorm) ? ('heading:' + headingSeg) : null
      };
    }

    // 优先级 4：主内容区首个可见标题
    if (heading) {
      var headingNorm = normalizeSceneSegment(heading);
      if (headingNorm) {
        return {
          sceneKey: 'heading:' + headingNorm,
          sceneTitle: heading,
          sceneSource: 'visibleHeading',
          rawSceneId: heading,
          legacySceneKey: null
        };
      }
    }

    // 兜底：文档标题或 default
    var fallbackTitle = safeTrim(document.title);
    return {
      sceneKey: fallbackTitle ? ('doc:' + normalizeSceneSegment(fallbackTitle)) : 'doc:default',
      sceneTitle: fallbackTitle || '默认页',
      sceneSource: 'fallback',
      rawSceneId: fallbackTitle || 'default',
      legacySceneKey: null
    };
  }

  function decodeURIComponentSafe(str) {
    try {
      return decodeURIComponent(str);
    } catch (_) {
      return str;
    }
  }

  function detectFeatures() {
    var mathNodes = document.querySelectorAll('.katex, .MathJax, mjx-container, math, .math[data-latex], [data-latex], .m-frac');
    var interactiveNodes = document.querySelectorAll('button, a[href], input, select, textarea, [role="button"], [role="tab"], [role="slider"], summary');
    var internalScroll = findPrimaryInternalScrollContainer();
    return {
      hasMath: mathNodes.length > 0,
      mathCount: mathNodes.length,
      interactiveCount: interactiveNodes.length,
      hasInternalScrollContainer: Boolean(internalScroll)
    };
  }

  function postPayload(payload) {
    window.__inkBridgeLastState = payload;

    // 1. iPadOS WKWebView
    try {
      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[HANDLER_NAME]) {
        window.webkit.messageHandlers[HANDLER_NAME].postMessage(payload);
      }
    } catch (_) {}

    // 2. Mac 浏览器测试版 iframe
    try {
      if (window.parent && window.parent !== window && typeof window.parent.postMessage === 'function') {
        window.parent.postMessage({
          source: MESSAGE_SOURCE,
          type: payload.type,
          sceneKey: payload.sceneKey,
          sceneTitle: payload.sceneTitle,
          sceneSource: payload.sceneSource,
          rawSceneId: payload.rawSceneId,
          legacySceneKey: payload.legacySceneKey,
          viewport: payload.viewport,
          features: payload.features,
          timestampMs: payload.timestampMs
        }, '*');
      }
    } catch (_) {}

    // 3. 本地宿主监听钩子（无 DOM 副作用，便于自动化测试断言）
    try {
      if (typeof window.__inkBridgeOnMessage === 'function') {
        window.__inkBridgeOnMessage(payload);
      }
      window.dispatchEvent(new CustomEvent('inkbridge:message', { detail: payload }));
    } catch (_) {}
  }

  function emit(eventType, force, preferredTarget, knownScene) {
    var activeModal = knownScene ? null : detectActiveModalOverlay();
    var scene = knownScene || detectScene(activeModal);
    var viewport = collectViewportState(preferredTarget, activeModal);
    var slide = scene.sceneSource === 'slide' ? activeSlideElement() : null;
    var vpSig = [
      viewport.containerId,
      Math.round(viewport.scrollX * 10),
      Math.round(viewport.scrollY * 10),
      Math.round(viewport.containerRect.x),
      Math.round(viewport.containerRect.y),
      Math.round(viewport.containerRect.width),
      Math.round(viewport.containerRect.height),
      Math.round(viewport.zoom * 1000),
      viewport.scrollRegions && JSON.stringify(viewport.scrollRegions),
      slide && slide.getAttribute('data-current-step'),
      slide && slide.querySelectorAll('[data-manual-revealed="1"]').length,
      slide && window.getComputedStyle(slide).getPropertyValue('--font-scale')
    ].join('|');

    if (eventType === 'sceneChange' && !force && scene.sceneKey === lastSceneKey) {
      return;
    }
    if (eventType === 'scroll' && !force && vpSig === lastViewportSig && scene.sceneKey === lastSceneKey) {
      return;
    }

    var sceneChanged = scene.sceneKey !== lastSceneKey;
    lastSceneKey = scene.sceneKey;
    lastViewportSig = vpSig;

    var payload = {
      type: eventType,
      sceneKey: scene.sceneKey,
      sceneTitle: scene.sceneTitle,
      sceneSource: scene.sceneSource,
      rawSceneId: scene.rawSceneId || null,
      legacySceneKey: scene.legacySceneKey || null,
      viewport: viewport,
      timestampMs: Date.now()
    };

    if (eventType === 'ready' || eventType === 'sceneChange' || sceneChanged) {
      payload.features = detectFeatures();
    }

    postPayload(payload);
  }

  function scheduleScrollEmit(target) {
    var hasTrackedRegions = Object.keys(scrollRegionElements).length > 0;
    if (target && target.nodeType === 1 && target !== document.documentElement && target !== document.body) {
      if (hasTrackedRegions) {
        // 多分栏/嵌套滚动区存在时，绝不让单个内部滚动区退化成全局 activeScrollElement 拖着全屏笔迹走
        activeScrollElement = null;
        pendingScrollTarget = null;
      } else if (isScrollableElement(target)) {
        // 避免点击滚动侧边栏导航时抢占主舞台容器锚点
        if (!isNavigationLikeElement(target) || !findPrimaryInternalScrollContainer()) {
          activeScrollElement = target;
          pendingScrollTarget = target;
        }
      }
    } else {
      pendingScrollTarget = hasTrackedRegions ? null : document;
    }

    if (scrollRafId) return;
    scrollRafId = window.requestAnimationFrame(function () {
      scrollRafId = 0;
      var t = pendingScrollTarget;
      pendingScrollTarget = null;
      emit('scroll', false, t === document ? null : t);
    });
  }

  function startTransitionSyncPump() {
    transitionPumpDeadline = Date.now() + 600;
    if (transitionPumpRafId) return;
    function pump() {
      transitionPumpRafId = 0;
      if (Date.now() > transitionPumpDeadline || activeTransitionCount <= 0) {
        activeTransitionCount = 0;
        emit('scroll', false, null);
        return;
      }
      emit('scroll', false, null);
      transitionPumpRafId = window.requestAnimationFrame(pump);
    }
    transitionPumpRafId = window.requestAnimationFrame(pump);
  }

  function scheduleSceneCheck() {
    if (sceneRafId) return;
    sceneRafId = window.requestAnimationFrame(function () {
      sceneRafId = 0;
      var activeModal = detectActiveModalOverlay();
      var current = detectScene(activeModal);
      if (current.sceneKey !== lastSceneKey) {
        // 场景切换或弹窗进出后重置活跃滚动容器，避免底层舞台与弹窗容器混淆
        if (
          lastSceneKey.indexOf('modal:') === 0 ||
          current.sceneKey.indexOf('modal:') === 0 ||
          (activeScrollElement && (!document.contains(activeScrollElement) || !isElementVisible(activeScrollElement)))
        ) {
          activeScrollElement = null;
        }
        emit('sceneChange', true, null);
      } else if (current.sceneSource === 'slide' || (!activeModal && (Object.keys(scrollRegionElements).length > 0 || activeTransitionCount > 0))) {
        // 分步揭示、侧栏折叠、重置或字号变化可能改变滚动区几何而不触发 scroll。
        emit('scroll', false, null, current);
      }
    });
  }

  function scheduleThrottledMutationSceneCheck() {
    var now = Date.now();
    var elapsed = now - lastMutationSceneCheckAt;
    if (elapsed >= MUTATION_THROTTLE_MS) {
      lastMutationSceneCheckAt = now;
      if (mutationTrailingTimerId) {
        window.clearTimeout(mutationTrailingTimerId);
        mutationTrailingTimerId = 0;
      }
      scheduleSceneCheck();
      return;
    }
    if (!mutationTrailingTimerId) {
      var remaining = MUTATION_THROTTLE_MS - elapsed;
      mutationTrailingTimerId = window.setTimeout(function () {
        mutationTrailingTimerId = 0;
        lastMutationSceneCheckAt = Date.now();
        scheduleSceneCheck();
      }, remaining > 0 ? remaining : MUTATION_THROTTLE_MS);
    }
  }

  // 只读命中探测：判断坐标是否落在交互控件或数学公式上（零 DOM 副作用）
  window.__inkBridgeHitTest = function (clientX, clientY) {
    var el = document.elementFromPoint(clientX, clientY);
    if (!el) {
      return { isInteractive: false, isMath: false, latex: null, tagName: null };
    }
    var interactive = el.closest ? el.closest('button, a[href], input, select, textarea, [role="button"], [role="tab"], [role="slider"], summary, label') : null;
    var mathEl = el.closest ? el.closest('.katex, .MathJax, mjx-container, math, .math[data-latex], [data-latex], .m-frac') : null;
    return {
      isInteractive: Boolean(interactive),
      isMath: Boolean(mathEl),
      latex: mathEl ? (extractMathLatex(mathEl) || safeTrim(mathEl.textContent)) : null,
      tagName: el.tagName ? el.tagName.toLowerCase() : null
    };
  };

  // MARK: 只读页面上下文与笔迹空间对齐抽取（零 DOM 副作用，受 <= 6000 字符预算约束）

  var EXTRACT_CONTEXT_MAX_CHARS = 6000;
  var MATH_NODE_SELECTOR = '.katex, .MathJax, mjx-container, math, .math[data-latex], [data-latex], .m-frac';

  function cssEscapeIdent(ident) {
    var raw = String(ident || '');
    if (!raw) return '';
    if (window.CSS && typeof window.CSS.escape === 'function') {
      try {
        return window.CSS.escape(raw);
      } catch (_) {}
    }
    return raw.replace(/([^\w-])/g, '\\$1');
  }

  function isUniqueElementId(id) {
    if (!id || !document.querySelectorAll) return false;
    try {
      return document.querySelectorAll('#' + cssEscapeIdent(id)).length === 1;
    } catch (_) {
      return false;
    }
  }

  function pickStableClasses(el) {
    if (!el || typeof el.className !== 'string') return [];
    var tokens = safeTrim(el.className).split(' ');
    var picked = [];
    for (var i = 0; i < tokens.length && picked.length < 2; i++) {
      var tok = tokens[i];
      if (!tok || tok.length > 36) continue;
      if (!/^[A-Za-z_][A-Za-z0-9_-]*$/.test(tok)) continue;
      if (/^(active|is-active|selected|is-selected|current|hover|focus|open|visible|hidden|show|shown)$/.test(tok)) continue;
      picked.push(tok);
    }
    return picked;
  }

  function buildCssSelector(el) {
    if (!el || el.nodeType !== 1) return '';
    if (el.id && isUniqueElementId(el.id)) {
      return '#' + cssEscapeIdent(el.id);
    }
    var parts = [];
    var cur = el;
    var depth = 0;
    while (cur && cur.nodeType === 1 && cur !== document.body && cur !== document.documentElement && depth < 5) {
      if (cur.id && isUniqueElementId(cur.id)) {
        parts.unshift('#' + cssEscapeIdent(cur.id));
        break;
      }
      var tag = cur.tagName ? cur.tagName.toLowerCase() : 'div';
      var seg = tag;
      var classes = pickStableClasses(cur);
      if (classes.length > 0) {
        seg += '.' + classes.map(cssEscapeIdent).join('.');
      }
      var parent = cur.parentElement;
      if (parent && parent.children) {
        var sameTagCount = 0;
        var sameTagIndex = 0;
        for (var i = 0; i < parent.children.length; i++) {
          var sib = parent.children[i];
          if (sib.tagName === cur.tagName) {
            sameTagCount++;
            if (sib === cur) sameTagIndex = sameTagCount;
          }
        }
        if (sameTagCount > 1 && sameTagIndex > 0) {
          seg += ':nth-of-type(' + sameTagIndex + ')';
        }
      }
      parts.unshift(seg);
      cur = parent;
      depth++;
    }
    return parts.join(' > ') || (el.tagName ? el.tagName.toLowerCase() : 'body');
  }

  function extractSingleMathLatex(node) {
    if (!node || node.nodeType !== 1) return '';
    if (node.getAttribute) {
      var direct = safeTrim(node.getAttribute('data-latex') || node.getAttribute('data-tex') || '');
      if (direct) return direct;
    }
    if (node.querySelector) {
      var katexAnn = node.querySelector('annotation[encoding="application/x-tex"]');
      if (katexAnn) {
        var tex = safeTrim(katexAnn.textContent || '');
        if (tex) return tex;
      }
      var mathScript = node.querySelector('script[type^="math/tex"]');
      if (mathScript) {
        var stex = safeTrim(mathScript.textContent || '');
        if (stex) return stex;
      }
    }
    if (node.classList && node.classList.contains('m-frac') && node.querySelector) {
      var numEl = node.querySelector('.m-num');
      var denEl = node.querySelector('.m-den');
      if (numEl && denEl) {
        var numTxt = safeTrim(numEl.textContent || '');
        var denTxt = safeTrim(denEl.textContent || '');
        if (numTxt || denTxt) {
          return '\\frac{' + numTxt + '}{' + denTxt + '}';
        }
      }
    }
    var mjxContainer = (node.tagName && node.tagName.toLowerCase() === 'mjx-container')
      ? node
      : (node.closest ? node.closest('mjx-container') : null);
    if (mjxContainer) {
      var mjxLatex = safeTrim(mjxContainer.getAttribute('data-latex') || '');
      if (mjxLatex) return mjxLatex;
      var mjxAnn = mjxContainer.querySelector ? mjxContainer.querySelector('annotation[encoding="application/x-tex"]') : null;
      if (mjxAnn) {
        var mjxTex = safeTrim(mjxAnn.textContent || '');
        if (mjxTex) return mjxTex;
      }
      var mjxMml = mjxContainer.querySelector ? mjxContainer.querySelector('mjx-assistive-mml') : null;
      if (mjxMml) {
        var mmlText = safeTrim(mjxMml.textContent || '');
        if (mmlText) return mmlText;
      }
      var aria = safeTrim(mjxContainer.getAttribute('aria-label') || '');
      if (aria) return aria;
    }
    if (node.tagName && node.tagName.toLowerCase() === 'math') {
      var mathAnn = node.querySelector ? node.querySelector('annotation[encoding="application/x-tex"]') : null;
      if (mathAnn) {
        var mt = safeTrim(mathAnn.textContent || '');
        if (mt) return mt;
      }
      return safeTrim(node.textContent || '');
    }
    return '';
  }

  function extractMathLatex(el) {
    if (!el || el.nodeType !== 1) return null;
    var own = extractSingleMathLatex(el);
    if (own) return own;
    if (el.closest) {
      var enclosingMath = el.closest(MATH_NODE_SELECTOR);
      if (enclosingMath && enclosingMath !== el) {
        var parentLatex = extractSingleMathLatex(enclosingMath);
        if (parentLatex) return parentLatex;
      }
    }
    if (!el.querySelectorAll) return null;
    var mathNodes = el.querySelectorAll(MATH_NODE_SELECTOR);
    if (!mathNodes || mathNodes.length === 0) return null;
    var collected = [];
    var seenTex = Object.create(null);
    for (var i = 0; i < mathNodes.length && collected.length < 8; i++) {
      var mn = mathNodes[i];
      if (mn.parentElement && mn.parentElement.closest && mn.parentElement.closest(MATH_NODE_SELECTOR) && el.contains(mn.parentElement.closest(MATH_NODE_SELECTOR))) {
        continue;
      }
      var tex = extractSingleMathLatex(mn);
      if (tex && !seenTex[tex]) {
        seenTex[tex] = true;
        collected.push(tex);
      }
    }
    return collected.length > 0 ? collected.join(' ; ') : null;
  }

  function isMathElement(el) {
    if (!el || el.nodeType !== 1) return false;
    try {
      return Boolean(el.matches && el.matches(MATH_NODE_SELECTOR));
    } catch (_) {
      return false;
    }
  }

  function extractReadableText(node, maxLen) {
    var limit = typeof maxLen === 'number' && maxLen > 0 ? maxLen : 320;
    var parts = [];
    var charCount = 0;

    function visit(cur, depth) {
      if (!cur || charCount >= limit || depth > 24) return;
      if (cur.nodeType === 3) {
        var txt = safeTrim(cur.nodeValue || '');
        if (txt) {
          parts.push(txt);
          charCount += txt.length + 1;
        }
        return;
      }
      if (cur.nodeType !== 1) return;
      var tag = cur.tagName ? cur.tagName.toUpperCase() : '';
      if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'TEMPLATE' || tag === 'NOSCRIPT') return;
      if (cur.hidden || (cur.getAttribute && cur.getAttribute('aria-hidden') === 'true')) return;
      var cls = typeof cur.className === 'string' ? cur.className : '';
      if (/\b(katex-mathml|sr-only|visually-hidden)\b/.test(cls)) return;
      if (tag === 'MJX-ASSISTIVE-MML') return;
      if (depth > 0) {
        var st = window.getComputedStyle(cur);
        if (st && (st.display === 'none' || st.visibility === 'hidden')) return;
      }
      if (isMathElement(cur)) {
        var latex = extractSingleMathLatex(cur);
        if (latex) {
          var wrapped = '$' + latex + '$';
          parts.push(wrapped);
          charCount += wrapped.length + 1;
          return;
        }
      }
      if (tag === 'IMG' && cur.getAttribute) {
        var alt = safeTrim(cur.getAttribute('alt') || '');
        if (alt) {
          parts.push('[图:' + alt + ']');
          charCount += alt.length + 4;
        }
        return;
      }
      var kids = cur.childNodes;
      if (!kids) return;
      for (var i = 0; i < kids.length && charCount < limit; i++) {
        visit(kids[i], depth + 1);
      }
    }

    visit(node, 0);
    var joined = safeTrim(parts.join(' '));
    if (joined.length > limit) {
      return joined.slice(0, Math.max(0, limit - 1)) + '…';
    }
    return joined;
  }

  function isNormalizedCoordRect(x, y, w, h, vw, vh) {
    if (!(vw > 10 && vh > 10)) return false;
    return x >= -0.05 && y >= -0.05 && w > 0 && h > 0 && w <= 1.05 && h <= 1.05 && (x + w) <= 1.05 && (y + h) <= 1.05;
  }

  function isNormalizedCoordPoint(x, y, vw, vh) {
    if (!(vw > 10 && vh > 10)) return false;
    return x >= -0.05 && y >= -0.05 && x <= 1.05 && y <= 1.05;
  }

  function normalizeRectInput(raw, vw, vh, forceNormalized) {
    if (!raw || typeof raw !== 'object') return null;
    var x = typeof raw.x === 'number' ? raw.x : (typeof raw.left === 'number' ? raw.left : NaN);
    var y = typeof raw.y === 'number' ? raw.y : (typeof raw.top === 'number' ? raw.top : NaN);
    var w = typeof raw.width === 'number'
      ? raw.width
      : (typeof raw.right === 'number' && !isNaN(x) ? raw.right - x : NaN);
    var h = typeof raw.height === 'number'
      ? raw.height
      : (typeof raw.bottom === 'number' && !isNaN(y) ? raw.bottom - y : NaN);
    if (!isFinite(x) || !isFinite(y) || !isFinite(w) || !isFinite(h)) return null;
    if (w < 0) { x = x + w; w = -w; }
    if (h < 0) { y = y + h; h = -h; }
    var useNorm = typeof forceNormalized === 'boolean'
      ? forceNormalized
      : isNormalizedCoordRect(x, y, w, h, vw, vh);
    if (useNorm) {
      x = x * vw;
      y = y * vh;
      w = w * vw;
      h = h * vh;
    }
    if (w <= 0 || h <= 0) return null;
    return {
      left: x,
      top: y,
      right: x + w,
      bottom: y + h,
      width: w,
      height: h
    };
  }

  function normalizePointInput(pt, vw, vh, forceNormalized) {
    if (!pt || typeof pt !== 'object') return null;
    var x = Number(pt.x);
    var y = Number(pt.y);
    if (!isFinite(x) || !isFinite(y)) return null;
    var useNorm = typeof forceNormalized === 'boolean'
      ? forceNormalized
      : isNormalizedCoordPoint(x, y, vw, vh);
    if (useNorm) {
      x = x * vw;
      y = y * vh;
    }
    return { x: x, y: y };
  }

  function rectIntersectionArea(a, b) {
    if (!a || !b) return 0;
    var ix = Math.min(a.right, b.right) - Math.max(a.left, b.left);
    var iy = Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top);
    if (ix <= 0 || iy <= 0) return 0;
    return ix * iy;
  }

  function rectDistance(a, b) {
    if (!a || !b) return Infinity;
    var dx = 0;
    if (a.right < b.left) dx = b.left - a.right;
    else if (b.right < a.left) dx = a.left - b.right;
    var dy = 0;
    if (a.bottom < b.top) dy = b.top - a.bottom;
    else if (b.bottom < a.top) dy = a.top - b.bottom;
    return Math.sqrt(dx * dx + dy * dy);
  }

  function pointToRectDistance(pt, r) {
    if (!pt || !r) return Infinity;
    var dx = pt.x < r.left ? (r.left - pt.x) : (pt.x > r.right ? (pt.x - r.right) : 0);
    var dy = pt.y < r.top ? (r.top - pt.y) : (pt.y > r.bottom ? (pt.y - r.bottom) : 0);
    return Math.sqrt(dx * dx + dy * dy);
  }

  function hasDirectNonEmptyTextNode(el) {
    if (!el || !el.childNodes) return false;
    for (var i = 0; i < el.childNodes.length; i++) {
      var child = el.childNodes[i];
      if (child.nodeType === 3 && safeTrim(child.nodeValue || '').length > 0) {
        return true;
      }
    }
    return false;
  }

  function detectScenePageIndex() {
    var slide = activeSlideElement();
    if (slide && slide.parentElement) {
      var pages = slide.parentElement.querySelectorAll(':scope > .slide');
      var idx = Array.prototype.indexOf.call(pages, slide);
      if (idx >= 0) return idx;
    }
    var paged = document.querySelector('[data-page-index]:not([hidden]), [data-page]:not([hidden])');
    if (paged && isElementVisible(paged)) {
      var raw = paged.getAttribute('data-page-index') || paged.getAttribute('data-page');
      var parsed = parseInt(raw, 10);
      if (!isNaN(parsed)) return parsed;
    }
    return null;
  }

  function collectSemanticDomCandidates(root, vw, vh, extraRect) {
    if (!root || !root.querySelectorAll) return [];
    var seen = typeof Set === 'function' ? new Set() : null;
    var candidates = [];

    function withinInterestWindow(r) {
      if (!r || r.width < 2 || r.height < 2) return false;
      var inViewport = r.bottom >= -120 && r.top <= vh + 120 && r.right >= -120 && r.left <= vw + 120;
      if (inViewport) return true;
      if (extraRect && rectIntersectionArea(r, extraRect) > 0) return true;
      return false;
    }

    function pushCandidate(el, isMath) {
      if (!el || el.nodeType !== 1) return;
      if (el === document.body || el === document.documentElement) return;
      if (seen) {
        if (seen.has(el)) return;
        seen.add(el);
      }
      if (!isElementVisible(el)) return;
      var rawRect = el.getBoundingClientRect();
      var r = {
        left: rawRect.left,
        top: rawRect.top,
        right: typeof rawRect.right === 'number' ? rawRect.right : (rawRect.left + rawRect.width),
        bottom: typeof rawRect.bottom === 'number' ? rawRect.bottom : (rawRect.top + rawRect.height),
        width: rawRect.width,
        height: rawRect.height
      };
      if (!withinInterestWindow(r)) return;
      // 跳过处于非激活幻灯片或隐藏分栏中的节点
      if (isElementInInactiveStage(el)) return;
      var latex = extractMathLatex(el);
      var text = extractReadableText(el, 220);
      var tag = el.tagName ? el.tagName.toLowerCase() : 'div';
      if (!latex && !text && tag !== 'svg' && tag !== 'canvas' && tag !== 'img' && tag !== 'input' && tag !== 'select' && tag !== 'textarea') {
        return;
      }
      candidates.push({
        el: el,
        tag: tag,
        rect: r,
        area: Math.max(1, r.width * r.height),
        isMath: Boolean(isMath || isMathElement(el)),
        latex: latex,
        text: text,
        selector: null
      });
    }

    // 1. 优先收集数学公式节点（保证 KaTeX / MathJax / data-latex / .m-frac 最高精度命中）
    var mathList = root.querySelectorAll(MATH_NODE_SELECTOR);
    for (var m = 0; m < mathList.length && candidates.length < 90; m++) {
      var mn = mathList[m];
      if (mn.parentElement && mn.parentElement.closest && mn.parentElement.closest(MATH_NODE_SELECTOR)) {
        continue;
      }
      pushCandidate(mn, true);
    }

    // 2. 语义内容块与交互元素
    var semanticSelector = [
      'h1', 'h2', 'h3', 'h4', 'h5', 'h6',
      'p', 'li', 'dt', 'dd', 'blockquote', 'figcaption', 'caption',
      'th', 'td', 'pre', 'code', 'label', 'button', 'a[href]',
      'input', 'select', 'textarea', '[role="slider"]', '[aria-pressed]',
      'img[alt]', 'svg', 'canvas',
      '.formula', '.equation', '.math', '.question', '.problem', '.step', '.card', '.callout',
      '[data-question]', '[data-problem]'
    ].join(', ');
    var semList = root.querySelectorAll(semanticSelector);
    for (var s = 0; s < semList.length && candidates.length < 220; s++) {
      var node = semList[s];
      // 避免把公式内部的零碎 span / svg 路径重复收入
      if (node.closest && node.closest('.katex, mjx-container, .MathJax') && !isMathElement(node)) {
        continue;
      }
      pushCandidate(node, false);
    }

    // 3. 兜底采集含直接文本节点的 div / section / article / span（兼容纯 div 排版课件）
    var fallbackList = root.querySelectorAll('div, section, article, span');
    for (var f = 0; f < fallbackList.length && candidates.length < 260; f++) {
      var fn = fallbackList[f];
      if (fn.closest && fn.closest('.katex, mjx-container, .MathJax')) continue;
      if (!hasDirectNonEmptyTextNode(fn)) continue;
      pushCandidate(fn, false);
    }

    return candidates;
  }

  function ensureCandidateSelector(cand) {
    if (!cand) return '';
    if (!cand.selector) {
      cand.selector = buildCssSelector(cand.el);
    }
    return cand.selector;
  }

  function extractTargetElements(candidates, captureRect) {
    if (!captureRect) return [];
    var hits = [];
    for (var i = 0; i < candidates.length; i++) {
      var c = candidates[i];
      var inter = rectIntersectionArea(c.rect, captureRect);
      if (inter <= 0) continue;
      var coverOfCand = inter / c.area;
      var coverOfCap = inter / Math.max(1, captureRect.width * captureRect.height);
      hits.push({
        cand: c,
        inter: inter,
        score: coverOfCand * 0.7 + coverOfCap * 0.5 + (c.isMath ? 0.45 : 0)
      });
    }
    if (hits.length === 0) return [];

    // 去除已被更精确子节点完整覆盖的重复父容器（例如包含同一公式/段落的大卡片）
    var filtered = [];
    for (var a = 0; a < hits.length; a++) {
      var cur = hits[a];
      var redundantParent = false;
      for (var b = 0; b < hits.length; b++) {
        if (a === b) continue;
        var other = hits[b];
        if (cur.cand.el.contains && cur.cand.el.contains(other.cand.el)) {
          var sameText = cur.cand.text && other.cand.text && cur.cand.text === other.cand.text;
          var hugeWrapper = cur.cand.area > Math.max(captureRect.width * captureRect.height * 2.2, other.cand.area * 2.5);
          if (sameText || hugeWrapper) {
            redundantParent = true;
            break;
          }
        }
      }
      if (!redundantParent) filtered.push(cur);
    }

    filtered.sort(function (left, right) {
      if (Math.abs(left.cand.rect.top - right.cand.rect.top) > 12) {
        return left.cand.rect.top - right.cand.rect.top;
      }
      if (Math.abs(left.cand.rect.left - right.cand.rect.left) > 12) {
        return left.cand.rect.left - right.cand.rect.left;
      }
      return right.score - left.score;
    });

    var out = [];
    for (var k = 0; k < filtered.length && out.length < 12; k++) {
      var item = filtered[k].cand;
      var entry = {
        selector: ensureCandidateSelector(item),
        tag: item.tag,
        text: item.text,
        rect: {
          x: roundCoord(item.rect.left),
          y: roundCoord(item.rect.top),
          width: roundCoord(item.rect.width),
          height: roundCoord(item.rect.height)
        }
      };
      if (item.latex) entry.latex = item.latex;
      out.push(entry);
    }
    return out;
  }

  function extractVisibleOutline(root, vw, vh) {
    var headings = [];
    var formulas = [];
    var summaryParts = [];
    var seenFormula = Object.create(null);

    if (!root || !root.querySelectorAll) {
      return { headings: headings, summary: '', formulas: formulas };
    }

    var headingNodes = root.querySelectorAll('h1, h2, h3, h4, [role="heading"], .stage-heading, .problem-title, .slide-title');
    for (var i = 0; i < headingNodes.length && headings.length < 12; i++) {
      var h = headingNodes[i];
      if (!isElementVisible(h) || isElementInInactiveStage(h)) continue;
      if (root === document.body && isNavigationLikeElement(h)) continue;
      var hr = h.getBoundingClientRect();
      if (hr.bottom <= 0 || hr.top >= vh || hr.right <= 0 || hr.left >= vw) continue;
      var hText = extractReadableText(h, 100);
      if (!hText) continue;
      headings.push({
        level: h.tagName ? h.tagName.toLowerCase() : 'h2',
        selector: buildCssSelector(h),
        text: hText
      });
    }

    var mathNodes = root.querySelectorAll(MATH_NODE_SELECTOR);
    for (var m = 0; m < mathNodes.length && formulas.length < 20; m++) {
      var mn = mathNodes[m];
      if (!isElementVisible(mn) || isElementInInactiveStage(mn)) continue;
      if (mn.parentElement && mn.parentElement.closest && mn.parentElement.closest(MATH_NODE_SELECTOR)) continue;
      var mr = mn.getBoundingClientRect();
      if (mr.bottom <= 0 || mr.top >= vh || mr.right <= 0 || mr.left >= vw) continue;
      var tex = extractSingleMathLatex(mn);
      if (!tex) continue;
      var dedupeKey = tex + '@' + Math.round(mr.top / 8);
      if (seenFormula[dedupeKey]) continue;
      seenFormula[dedupeKey] = true;
      formulas.push({
        selector: buildCssSelector(mn),
        latex: tex
      });
    }

    var textNodes = root.querySelectorAll('p, li, blockquote, figcaption, .problem, .question, .step, td, th, div');
    var summaryBudget = 1200;
    var summaryLen = 0;
    var seenText = Object.create(null);
    for (var t = 0; t < textNodes.length && summaryLen < summaryBudget; t++) {
      var tn = textNodes[t];
      var tag = tn.tagName ? tn.tagName.toUpperCase() : '';
      if (tag === 'DIV' && !hasDirectNonEmptyTextNode(tn)) continue;
      if (!isElementVisible(tn) || isElementInInactiveStage(tn)) continue;
      if (root === document.body && isNavigationLikeElement(tn)) continue;
      if (tn.closest && tn.closest('.katex, mjx-container, .MathJax')) continue;
      var tr = tn.getBoundingClientRect();
      if (tr.bottom <= 0 || tr.top >= vh || tr.right <= 0 || tr.left >= vw) continue;
      var chunk = extractReadableText(tn, 200);
      if (!chunk || chunk.length < 2 || seenText[chunk]) continue;
      seenText[chunk] = true;
      summaryParts.push(chunk);
      summaryLen += chunk.length + 3;
    }

    var summary = summaryParts.join(' | ');
    if (summary.length > summaryBudget) {
      summary = summary.slice(0, summaryBudget - 1) + '…';
    }
    return {
      headings: headings,
      summary: summary,
      formulas: formulas
    };
  }

  function findControlLabel(el) {
    if (!el || el.nodeType !== 1) return '';
    var aria = safeTrim(el.getAttribute ? (el.getAttribute('aria-label') || el.getAttribute('title') || el.getAttribute('placeholder') || '') : '');
    if (aria) return aria;
    if (el.id && document.querySelector) {
      try {
        var linked = document.querySelector('label[for="' + cssEscapeIdent(el.id) + '"]');
        if (linked) {
          var lText = safeTrim(linked.textContent || '');
          if (lText) return lText;
        }
      } catch (_) {}
    }
    var parentLabel = el.closest ? el.closest('label') : null;
    if (parentLabel) {
      var pText = safeTrim(parentLabel.textContent || '');
      if (pText) return pText.slice(0, 60);
    }
    var tag = el.tagName ? el.tagName.toLowerCase() : '';
    if (tag === 'input' || tag === 'select' || tag === 'textarea') {
      return safeTrim((el.getAttribute && el.getAttribute('name')) || '').slice(0, 60);
    }
    var ownText = safeTrim(el.textContent || '');
    return ownText.slice(0, 60);
  }

  function extractInteractiveState(root, vw, vh) {
    var controls = [];
    if (root && root.querySelectorAll) {
      var nodes = root.querySelectorAll('input, select, textarea, [role="slider"], [aria-pressed], [role="switch"], [role="checkbox"], [role="radio"]');
      for (var i = 0; i < nodes.length && controls.length < 24; i++) {
        var el = nodes[i];
        if (!isElementVisible(el) || isElementInInactiveStage(el)) continue;
        var r = el.getBoundingClientRect();
        if (r.bottom <= 0 || r.top >= vh || r.right <= 0 || r.left >= vw) continue;
        var tag = el.tagName ? el.tagName.toLowerCase() : 'div';
        var type = (el.getAttribute && el.getAttribute('type')) ? el.getAttribute('type').toLowerCase() : (el.getAttribute ? (el.getAttribute('role') || '') : '');
        if (type === 'password') continue;
        var item = {
          selector: buildCssSelector(el),
          tag: tag
        };
        if (type) item.type = type;
        var label = findControlLabel(el);
        if (label) item.label = label;
        if (tag === 'input') {
          if (type === 'checkbox' || type === 'radio') {
            item.checked = Boolean(el.checked);
          } else {
            item.value = String(el.value !== undefined && el.value !== null ? el.value : '').slice(0, 120);
            if (type === 'range') {
              if (el.min !== '') item.min = el.min;
              if (el.max !== '') item.max = el.max;
            }
          }
        } else if (tag === 'select') {
          item.value = String(el.value || '').slice(0, 120);
          if (el.options && el.selectedIndex >= 0 && el.options[el.selectedIndex]) {
            item.selectedText = safeTrim(el.options[el.selectedIndex].textContent || '').slice(0, 80);
          }
        } else if (tag === 'textarea') {
          item.value = safeTrim(String(el.value || '')).slice(0, 160);
        } else {
          var ariaNow = el.getAttribute('aria-valuenow');
          if (ariaNow !== null) item.value = ariaNow;
          var ariaPressed = el.getAttribute('aria-pressed');
          if (ariaPressed !== null) item.pressed = (ariaPressed === 'true');
          var ariaChecked = el.getAttribute('aria-checked');
          if (ariaChecked !== null) item.checked = (ariaChecked === 'true');
        }
        controls.push(item);
      }
    }

    var selectionText = null;
    try {
      var sel = window.getSelection ? window.getSelection() : null;
      var rawSel = sel ? safeTrim(String(sel.toString() || '')) : '';
      if (rawSel) {
        selectionText = rawSel.slice(0, 320);
      }
    } catch (_) {}

    return {
      controls: controls,
      selection: selectionText
    };
  }

  function matchInkMarksToDom(candidates, inkMarks, vw, vh) {
    if (!Array.isArray(inkMarks) || inkMarks.length === 0) return [];
    var matches = [];
    var MAX_NEAREST_PX = 140;

    for (var i = 0; i < inkMarks.length && matches.length < 24; i++) {
      var mark = inkMarks[i];
      if (!mark || typeof mark !== 'object') continue;
      var markIdx = typeof mark.markIndex === 'number' ? mark.markIndex : i;
      var kind = safeTrim(String(mark.kind || 'mark'));
      var color = safeTrim(String(mark.color || ''));
      var forceNorm = typeof mark.normalized === 'boolean' ? mark.normalized : undefined;
      var markRect = normalizeRectInput(mark.rect || mark.bounds || mark, vw, vh, forceNorm);
      var tipPt = normalizePointInput(mark.tip || mark.end, vw, vh, forceNorm);
      var nearbyText = safeTrim(String(mark.nearbyHandwriting || mark.text || ''));

      var best = null;
      var matchType = 'none';
      var bestDist = Infinity;

      if (kind === 'arrow' && tipPt) {
        // 箭头优先匹配箭头终点（tip）命中的最具体节点，其次距 tip 最近的节点
        var bestContainScore = -1;
        for (var c = 0; c < candidates.length; c++) {
          var cand = candidates[c];
          var dTip = pointToRectDistance(tipPt, cand.rect);
          if (dTip === 0) {
            var specScore = (cand.isMath ? 3.0 : 1.0) + 10000 / Math.max(400, cand.area);
            if (specScore > bestContainScore) {
              bestContainScore = specScore;
              best = cand;
              matchType = 'contains';
              bestDist = 0;
            }
          } else if (matchType !== 'contains' && dTip <= MAX_NEAREST_PX) {
            var adjusted = dTip - (cand.isMath ? 8 : 0);
            if (adjusted < bestDist) {
              bestDist = adjusted;
              best = cand;
              matchType = 'nearest';
            }
          }
        }
        if (best && matchType === 'nearest') {
          bestDist = pointToRectDistance(tipPt, best.rect);
        }
      } else if (markRect) {
        var markArea = Math.max(1, markRect.width * markRect.height);
        var bestScore = -1;
        for (var j = 0; j < candidates.length; j++) {
          var cand2 = candidates[j];
          var inter = rectIntersectionArea(markRect, cand2.rect);
          if (inter > 0) {
            var minArea = Math.max(1, Math.min(markArea, cand2.area));
            var overlapRatio = inter / minArea;
            var unionArea = Math.max(1, markArea + cand2.area - inter);
            var iou = inter / unionArea;
            // 抑制巨大容器盖过内部公式或段落
            var wrapperPenalty = cand2.area > markArea * 6 ? 0.55 : 0;
            var score = iou * 2.2 + overlapRatio * 0.85 + (cand2.isMath ? 0.55 : 0) - wrapperPenalty;
            if (score > bestScore) {
              bestScore = score;
              best = cand2;
              matchType = 'intersect';
              bestDist = 0;
            }
          } else if (matchType !== 'intersect') {
            var dist = rectDistance(markRect, cand2.rect);
            if (dist <= MAX_NEAREST_PX) {
              var adjDist = dist - (cand2.isMath ? 6 : 0);
              if (adjDist < bestDist) {
                bestDist = adjDist;
                best = cand2;
                matchType = 'nearest';
              }
            }
          }
        }
        if (best && matchType === 'nearest') {
          bestDist = rectDistance(markRect, best.rect);
        }
      }

      var matchObj = {
        markIndex: markIdx,
        kind: kind,
        color: color || null,
        targetSelector: best ? ensureCandidateSelector(best) : null,
        targetTag: best ? best.tag : null,
        targetLatex: best && best.latex ? best.latex : null,
        targetText: best && best.text ? best.text.slice(0, 160) : null,
        matchType: matchType,
        distancePx: isFinite(bestDist) ? Math.round(bestDist) : null
      };
      if (nearbyText) {
        matchObj.nearbyHandwriting = nearbyText.slice(0, 120);
      }
      matches.push(matchObj);
    }

    return matches;
  }

  function trimContextToBudget(payload, maxChars) {
    function serializedLen(obj) {
      try {
        return JSON.stringify(obj).length;
      } catch (_) {
        return 0;
      }
    }

    if (serializedLen(payload) <= maxChars) return payload;

    // 1. 优先压缩大段可见摘要
    var summaryCaps = [700, 350, 140, 0];
    for (var s = 0; s < summaryCaps.length && serializedLen(payload) > maxChars; s++) {
      if (payload.visibleOutline && typeof payload.visibleOutline.summary === 'string') {
        var cap = summaryCaps[s];
        payload.visibleOutline.summary = cap === 0
          ? ''
          : (payload.visibleOutline.summary.length > cap
            ? payload.visibleOutline.summary.slice(0, cap - 1) + '…'
            : payload.visibleOutline.summary);
      }
    }

    // 2. 依次裁剪次要列表条目数
    while (serializedLen(payload) > maxChars && payload.visibleOutline && payload.visibleOutline.formulas && payload.visibleOutline.formulas.length > 6) {
      payload.visibleOutline.formulas.pop();
    }
    while (serializedLen(payload) > maxChars && payload.interactiveState && payload.interactiveState.controls && payload.interactiveState.controls.length > 8) {
      payload.interactiveState.controls.pop();
    }
    while (serializedLen(payload) > maxChars && payload.visibleOutline && payload.visibleOutline.headings && payload.visibleOutline.headings.length > 5) {
      payload.visibleOutline.headings.pop();
    }
    if (serializedLen(payload) > maxChars && payload.targetElements) {
      for (var i = 0; i < payload.targetElements.length; i++) {
        if (payload.targetElements[i].text && payload.targetElements[i].text.length > 100) {
          payload.targetElements[i].text = payload.targetElements[i].text.slice(0, 99) + '…';
        }
      }
    }
    while (serializedLen(payload) > maxChars && payload.targetElements && payload.targetElements.length > 4) {
      payload.targetElements.pop();
    }
    if (serializedLen(payload) > maxChars && payload.inkDomMatches) {
      for (var j = 0; j < payload.inkDomMatches.length; j++) {
        if (payload.inkDomMatches[j].targetText && payload.inkDomMatches[j].targetText.length > 80) {
          payload.inkDomMatches[j].targetText = payload.inkDomMatches[j].targetText.slice(0, 79) + '…';
        }
      }
    }
    while (serializedLen(payload) > maxChars && payload.inkDomMatches && payload.inkDomMatches.length > 6) {
      payload.inkDomMatches.pop();
    }
    while (serializedLen(payload) > maxChars && payload.visibleOutline && payload.visibleOutline.formulas && payload.visibleOutline.formulas.length > 0) {
      payload.visibleOutline.formulas.pop();
    }
    while (serializedLen(payload) > maxChars && payload.interactiveState && payload.interactiveState.controls && payload.interactiveState.controls.length > 0) {
      payload.interactiveState.controls.pop();
    }
    while (serializedLen(payload) > maxChars && payload.targetElements && payload.targetElements.length > 1) {
      payload.targetElements.pop();
    }
    while (serializedLen(payload) > maxChars && payload.inkDomMatches && payload.inkDomMatches.length > 1) {
      payload.inkDomMatches.pop();
    }
    return payload;
  }

  window.__inkBridgeExtractContext = function (captureRect, inkMarks) {
    var docEl = document.documentElement;
    var vw = window.innerWidth || (docEl ? docEl.clientWidth : 0) || 0;
    var vh = window.innerHeight || (docEl ? docEl.clientHeight : 0) || 0;

    var activeModal = detectActiveModalOverlay();
    var scene = detectScene(activeModal);
    var slideRoot = activeModal ? (activeModal.cardEl || activeModal.overlayEl) : (activeSlideElement() || findMainContentRoot() || document.body);
    var normCapture = normalizeRectInput(captureRect, vw, vh);
    var hasInkMarks = Array.isArray(inkMarks) && inkMarks.length > 0;
    var candidates = (normCapture || hasInkMarks)
      ? collectSemanticDomCandidates(slideRoot, vw, vh, normCapture)
      : [];

    var result = {
      scene: {
        sceneKey: scene.sceneKey,
        sceneTitle: scene.sceneTitle,
        sceneSource: scene.sceneSource,
        pageIndex: detectScenePageIndex(),
        activeModal: activeModal ? {
          sceneKey: activeModal.sceneKey,
          sceneTitle: activeModal.sceneTitle,
          rawSceneId: activeModal.rawSceneId
        } : null
      },
      targetElements: normCapture ? extractTargetElements(candidates, normCapture) : [],
      visibleOutline: extractVisibleOutline(slideRoot, vw, vh),
      interactiveState: extractInteractiveState(slideRoot, vw, vh),
      inkDomMatches: hasInkMarks ? matchInkMarksToDom(candidates, inkMarks, vw, vh) : []
    };

    return trimContextToBudget(result, EXTRACT_CONTEXT_MAX_CHARS);
  };

  window.__inkBridgeGetState = function () {
    var activeModal = detectActiveModalOverlay();
    var scene = detectScene(activeModal);
    return {
      sceneKey: scene.sceneKey,
      sceneTitle: scene.sceneTitle,
      sceneSource: scene.sceneSource,
      rawSceneId: scene.rawSceneId || null,
      legacySceneKey: scene.legacySceneKey || null,
      viewport: collectViewportState(null, activeModal),
      features: detectFeatures()
    };
  };

  window.__inkBridgeForceSync = function (eventType) {
    emit(eventType || 'ready', true, null);
  };

  // 监听主文档滚动 + 捕获阶段监听内部 100dvh 舞台滚动容器
  window.addEventListener('scroll', function () {
    scheduleScrollEmit(document);
  }, { passive: true });

  document.addEventListener('scroll', function (evt) {
    scheduleScrollEmit(evt.target);
  }, { capture: true, passive: true });

  window.addEventListener('resize', function () {
    window.requestAnimationFrame(function () {
      emit('resize', true, null);
    });
  }, { passive: true });

  if (window.visualViewport) {
    window.visualViewport.addEventListener('resize', function () {
      scheduleScrollEmit(activeScrollElement || document);
    }, { passive: true });
    window.visualViewport.addEventListener('scroll', function () {
      scheduleScrollEmit(activeScrollElement || document);
    }, { passive: true });
  }

  // 监听章节/Tab/路由切换
  window.addEventListener('hashchange', scheduleSceneCheck, { passive: true });
  window.addEventListener('popstate', scheduleSceneCheck, { passive: true });

  // 轻量无侵入后置钩子：捕获纯脚本调用 history.pushState / replaceState 的路由变化
  try {
    if (window.history && !window.__INK_BRIDGE_HISTORY_HOOKED__) {
      window.__INK_BRIDGE_HISTORY_HOOKED__ = true;
      ['pushState', 'replaceState'].forEach(function (methodName) {
        var originalFn = window.history[methodName];
        if (typeof originalFn !== 'function') return;
        window.history[methodName] = function () {
          var result = originalFn.apply(this, arguments);
          try {
            scheduleSceneCheck();
          } catch (_) {}
          return result;
        };
      });
    }
  } catch (_) {}
  document.addEventListener('click', function () {
    // 延迟一帧等待原页面点击事件完成 DOM 切换
    scheduleSceneCheck();
  }, { capture: true, passive: true });
  document.addEventListener('keyup', function () {
    scheduleSceneCheck();
  }, { capture: true, passive: true });
  document.addEventListener('transitionend', function () {
    activeTransitionCount = Math.max(0, activeTransitionCount - 1);
    scheduleSceneCheck();
    scheduleScrollEmit(null);
  }, { capture: true, passive: true });
  document.addEventListener('transitioncancel', function () {
    activeTransitionCount = Math.max(0, activeTransitionCount - 1);
    scheduleSceneCheck();
    scheduleScrollEmit(null);
  }, { capture: true, passive: true });
  document.addEventListener('transitionstart', function () {
    activeTransitionCount++;
    scheduleSceneCheck();
    if (Object.keys(scrollRegionElements).length > 0) {
      startTransitionSyncPump();
    }
    if (!transitionFollowupTimerId) {
      transitionFollowupTimerId = window.setTimeout(function () {
        transitionFollowupTimerId = 0;
        scheduleSceneCheck();
        scheduleScrollEmit(null);
      }, 32);
    }
  }, { capture: true, passive: true });
  document.addEventListener('animationend', function () {
    scheduleSceneCheck();
  }, { capture: true, passive: true });

  // 轻量级节流 MutationObserver（>= 80ms + 尾部补检）捕获脚本触发的弹窗 / Tab / Step / Hidden 切换，杜绝动画/计时器引发高频回流
  if (typeof MutationObserver === 'function' && document.documentElement) {
    var observer = new MutationObserver(function (changes) {
      // 键盘和脚本也能直接翻页，和按钮一样在下一帧同步，避免落入普通动画的 80ms 节流。
      for (var i = 0; i < changes.length; i++) {
        var change = changes[i];
        if ((change.attributeName === 'class' || change.attributeName === 'data-slide-index' ||
             change.attributeName === 'data-slide' || change.attributeName === 'data-current-step') && change.target.matches(activeSlideSelector)) {
          scheduleSceneCheck();
          return;
        }
      }
      scheduleThrottledMutationSceneCheck();
    });
    observer.observe(document.documentElement, {
      subtree: true,
      childList: true,
      characterData: true,
      attributes: true,
      attributeFilter: ['class', 'style', 'open', 'hidden', 'aria-hidden', 'aria-modal', 'aria-selected', 'aria-current', 'aria-pressed', 'data-slide-index', 'data-slide', 'data-current-step', 'data-manual-revealed']
    });
  }

  function init() {
    emit('ready', true, null);
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init, { once: true });
  } else {
    init();
  }
})();

"""#
}
