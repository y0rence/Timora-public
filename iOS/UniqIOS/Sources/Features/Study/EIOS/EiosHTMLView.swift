import SwiftUI
import SafariServices
import WebKit

// MARK: - Ссылки

/// Куда ведёт нажатая ссылка из материалов ЭИОС. Всё открывается внутри приложения.
enum EiosLink: Equatable {
    case file(href: String, name: String)
    case module(cm: Int, mod: String)
    case course(id: Int)
    case external(href: String)
    /// Нажата кнопка «Проверить» в вопросе с несколькими попытками: страницу нужно сохранить с этим полем.
    case submit(name: String)
}

// MARK: - Оформление и скрипты страницы

/// Стили Timora для HTML из ЭИОС: те же цвета, шрифты и скругления, что в приложении, светлая и тёмная тема.
enum EiosWebStyle {
    /// false — общий каркас страницы (поля, прокрутка), true — текст внутри карточки приложения без полей.
    static func css(inline: Bool) -> String {
        let size = inline ? 13.5 : 15.0
        return """
        :root{--bg:#F6F6F7;--surface:#FFFFFF;--surface-muted:#F2F2F3;--ink:#141414;--ink-secondary:#808080;\
        --ink-tertiary:#A0A0A4;--border:#E2E2E4;--positive:#2E7D5B;--warning:#B07B26;--critical:#B3261E}
        @media (prefers-color-scheme:dark){:root{--bg:#101012;--surface:#17171A;--surface-muted:#212127;\
        --ink:#F2F2F4;--ink-secondary:#9A9AA2;--ink-tertiary:#6E6E78;--border:#2B2B32;--positive:#4FB088;\
        --warning:#D9A441;--critical:#E5645C}}
        html{\(inline ? "background:transparent" : "background:var(--bg)");-webkit-text-size-adjust:100%}
        body{margin:0;padding:\(inline ? "0" : "14px 18px calc(22px + env(safe-area-inset-bottom))");color:var(--ink);\
        font:\(size)px/1.58 -apple-system,BlinkMacSystemFont,"SF Pro Text","Helvetica Neue",sans-serif;\
        -webkit-font-smoothing:antialiased;overflow-wrap:anywhere}
        p{margin:0 0 12px}
        h1,h2,h3,h4,h5,h6{font-weight:700;line-height:1.25;margin:18px 0 8px;color:var(--ink)}
        h1{font-size:22px}h2{font-size:19.5px}h3{font-size:17px}h4,h5,h6{font-size:15px}
        ul,ol{padding-left:22px;margin:0 0 12px}li{margin:4px 0}
        a{color:var(--ink);text-decoration:underline;text-decoration-color:var(--ink-tertiary);text-underline-offset:3px}
        img,video{max-width:100%;height:auto;border-radius:12px;margin:8px 0}
        audio{max-width:100%;margin:8px 0}
        table{max-width:100%;width:auto;border-collapse:collapse;margin:0 0 12px;font-size:14px}
        th,td{border:1px solid var(--border);padding:8px 10px;text-align:left;vertical-align:top}
        th{background:var(--surface-muted);font-weight:600}
        blockquote{margin:0 0 12px;padding:8px 14px;border-left:3px solid var(--border);color:var(--ink-secondary)}
        hr{border:0;border-top:1px solid var(--border);margin:16px 0}
        code,pre{font:13px/1.5 ui-monospace,SFMono-Regular,Menlo,monospace}
        pre{background:var(--surface-muted);padding:12px;border-radius:12px;white-space:pre-wrap}
        .m-embed{display:block;padding:12px 14px;border:1px solid var(--border);border-radius:12px;margin:8px 0;\
        text-decoration:none;font-weight:600}
        .m-sr-only,.m-accesshide{position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0 0 0 0)}
        .m-que{margin:0;padding:0;border:0;background:transparent}
        input[type=hidden]{display:none}
        .m-qtext{font-size:\(size)px}
        .m-ablock,.m-answer,.m-im-controls{margin-top:10px}
        .m-answer div{margin:6px 0}
        label{cursor:pointer}
        input[type=radio],input[type=checkbox]{width:20px;height:20px;margin:0 8px 0 0;accent-color:var(--ink);\
        vertical-align:middle}
        input[type=text],input[type=number],textarea,select{font:inherit;color:var(--ink);\
        background:var(--surface-muted);border:1px solid var(--border);border-radius:11.5px;padding:10px 12px;\
        margin:6px 0 10px;max-width:100%}
        textarea{min-height:110px;width:100%}
        select.m-ddwtos-select{padding:4px 8px;margin:0 2px}
        .m-quiz-note{color:var(--warning);font-size:13px}
        .m-quiz-check{display:inline-block;padding:6px 12px;border:1px solid var(--border);border-radius:999px;\
        font-size:13px;font-weight:600}
        .q-head{font-size:11.5px;font-weight:700;letter-spacing:.6px;text-transform:uppercase;\
        color:var(--ink-secondary);margin:0 0 8px}
        .q-note{background:color-mix(in srgb,var(--warning) 14%,transparent);color:var(--warning);\
        border-radius:11.5px;padding:9px 12px;margin:0 0 10px;font-size:13px}
        .m-formulation{color:var(--ink)}
        .m-outcome{margin:10px 0 0;font-size:14px;font-weight:600;color:var(--ink-secondary)}
        .m-specificfeedback,.m-generalfeedback,.m-feedback{background:var(--surface-muted);border-radius:11.5px;\
        padding:10px 12px;margin:10px 0 0;font-size:14px}
        .m-rightanswer{margin:10px 0 0;padding:10px 12px;border-radius:11.5px;font-size:14px;\
        background:color-mix(in srgb,var(--positive) 12%,transparent);color:var(--positive)}
        .m-correct{color:var(--positive)}.m-incorrect{color:var(--critical)}.m-partiallycorrect{color:var(--warning)}
        .m-gradingdetails,.m-gradingdetailsrow,.m-que .m-info{font-size:13px;color:var(--ink-secondary)}
        .m-que input:disabled,.m-que select:disabled{opacity:1}
        .q-unsupported{padding:12px 14px;border:1px dashed var(--border);border-radius:11.5px;\
        color:var(--ink-secondary);font-size:14px}
        """
    }

    static func document(_ body: String, inline: Bool, interactive: Bool) -> String {
        // Мост нужен всегда: он сообщает высоту. Без взаимодействия WebView просто не принимает касания.
        let script = EiosWebScript.bridge
        return "<!DOCTYPE html><html><head><meta charset='utf-8'>"
            + "<meta name='viewport' content='width=device-width, initial-scale=1, viewport-fit=cover'>"
            + "<meta name='color-scheme' content='light dark'>"
            + "<style>\(css(inline: inline))</style></head><body data-timora-material>\(body)<script>\(script)</script></body></html>"
    }
}

/// Скрипты страницы. Материалы проходят через этот мост: ссылка, файл и высота текста уходят в приложение.
enum EiosWebScript {
    /// Перехватывает нажатия ссылок и сообщает высоту содержимого.
    static let bridge = """
    (function(){
      function post(data){ if(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.timora){ window.webkit.messageHandlers.timora.postMessage(data); } }
      document.addEventListener('click', function(e){
        var hit = e.target; while(hit && hit !== document && !(hit.dataset && hit.dataset.submit)){ hit = hit.parentNode; }
        if(hit && hit !== document && hit.dataset.submit){ e.preventDefault(); post({kind:'check', name:hit.dataset.submit}); return; }
        var node = e.target; while(node && node !== document && !(node.tagName === 'A')){ node = node.parentNode; }
        if(!node || node.tagName !== 'A') return;
        var href = node.getAttribute('href') || '';
        if(href.charAt(0) === '#' && !node.dataset.cm && !node.dataset.course && !node.dataset.file) return;
        e.preventDefault();
        if(node.dataset.file || href.indexOf('/api/mini/eios/file/') === 0){ post({kind:'file', href:href, name:node.dataset.file || ''}); return; }
        if(node.dataset.cm){ post({kind:'module', cm:String(node.dataset.cm), mod:node.dataset.mod || ''}); return; }
        if(node.dataset.course){ post({kind:'course', id:String(node.dataset.course)}); return; }
        if(href){ post({kind:'external', href:href}); }
      }, true);
      document.addEventListener('focusin', function(e){
        var tag = (e.target && e.target.tagName || '').toLowerCase();
        if(tag === 'input' || tag === 'textarea' || tag === 'select'){ post({kind:'focus'}); }
      }, true);
      function report(){ post({kind:'height', value:document.documentElement.scrollHeight}); }
      if(window.ResizeObserver){ new ResizeObserver(report).observe(document.documentElement); }
      window.addEventListener('load', report); report();
    })();
    """

    /// Ответы со страницы теста: только выбранные и заполненные поля с именами вида q1:1_answer.
    static let answers = """
    (function(){
      if (!document.body || !document.body.hasAttribute('data-timora-material')) return null;
      var out = [];
      var fields = document.querySelectorAll('input[name], select[name], textarea[name]');
      for(var i = 0; i < fields.length; i++){
        var f = fields[i]; var name = f.getAttribute('name'); if(!name) continue;
        var type = (f.getAttribute('type') || f.tagName).toLowerCase();
        if(type === 'radio' || type === 'checkbox'){ if(f.checked){ out.push({name:name, value:f.value}); } continue; }
        if(f.disabled) continue;
        out.push({name:name, value:f.value || ''});
      }
      return JSON.stringify(out);
    })();
    """
}

// MARK: - Управление WebView из SwiftUI

/// Даёт экрану попытки доступ к странице теста: собрать ответы, принять ссылку.
@MainActor
final class EiosWebController {
    /// Все тексты страницы попытки: вопросы лежат в разных WebView, ответы собираем из каждого.
    private var webs: [ObjectIdentifier: WKWebView] = [:]

    fileprivate func attach(_ web: WKWebView) { webs[ObjectIdentifier(web)] = web }
    fileprivate func detach(_ web: WKWebView) { webs[ObjectIdentifier(web)] = nil }

    /// Ответы, отмеченные и введённые на показанной странице (в порядке вопросов).
    func answers(expecting questionCount: Int) async throws -> [[String: String]] {
        let currentWebs = Array(webs.values)
        guard questionCount > 0, currentWebs.count == questionCount else { throw Self.unreadable }
        var rows: [[String: String]] = []
        for web in currentWebs {
            try Task.checkCancellation()
            guard !web.isLoading else { throw Self.unreadable }
            let value = try await web.evaluateJavaScript(EiosWebScript.answers)
            rows += try Self.decodeAnswers(value)
        }
        return rows
    }

    static func decodeAnswers(_ value: Any?) throws -> [[String: String]] {
        guard let text = value as? String, let data = text.data(using: .utf8),
              let rows = try? JSONDecoder().decode([[String: String]].self, from: data) else {
            throw unreadable
        }
        return rows
    }

    private static let unreadable = EiosAPIError(status: 0, code: "answers",
                                                message: "Не удалось прочитать ответы. Дождитесь загрузки вопросов и повторите.")
}

/// HTML из ЭИОС в дизайне Timora. Сервер уже вычистил опасное (eios_moodle.clean_html);
/// здесь — оформление под приложение и мост для ссылок, файлов и ответов.
struct EiosHTMLView: UIViewRepresentable {
    var html: String
    /// true — занимает весь экран и прокручивается сам; иначе — встраивается в список и сам сообщает высоту.
    var fill = true
    /// false — текст нельзя выделить, ссылки не нажимаются: вся прокрутка достаётся внешнему списку.
    var interactive = true
    @Binding var height: CGFloat
    var controller: EiosWebController?
    var onLink: ((EiosLink) -> Void)?
    /// Поле в тексте получило фокус (например, под клавиатурой) — экрану стоит прокрутить к нему.
    var onFocus: (() -> Void)?
    @Environment(\.colorScheme) private var colorScheme

    init(html: String, fill: Bool = true, interactive: Bool = true, height: Binding<CGFloat> = .constant(0),
         controller: EiosWebController? = nil, onLink: ((EiosLink) -> Void)? = nil,
         onFocus: (() -> Void)? = nil) {
        self.html = html
        self.fill = fill
        self.interactive = interactive
        _height = height
        self.controller = controller
        self.onLink = onLink
        self.onFocus = onFocus
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.dataDetectorTypes = []
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.allowsLinkPreview = false
        web.allowsBackForwardNavigationGestures = false
        web.navigationDelegate = context.coordinator
        configuration.userContentController.add(context.coordinator, name: "timora")
        context.coordinator.attach(web)
        return web
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        // Обработчик держится за координатор сильно — снимаем, иначе WebView не освобождается.
        web.configuration.userContentController.removeScriptMessageHandler(forName: "timora")
        coordinator.parent.controller?.detach(web)
        web.stopLoading()
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.apply(colorScheme, to: web)
        context.coordinator.render(html, in: web)
        web.scrollView.isScrollEnabled = fill
        web.scrollView.contentInsetAdjustmentBehavior = fill ? .always : .never
        web.isUserInteractionEnabled = interactive
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: EiosHTMLView
        private var loadedKey = ""
        private var expectingLoad = false
        private var scheme: UIUserInterfaceStyle = .unspecified

        init(_ parent: EiosHTMLView) {
            self.parent = parent
        }

        func attach(_ web: WKWebView) {
            parent.controller?.detach(web)
            parent.controller?.attach(web)
        }

        /// Тема WebView повторяет тему приложения — медиазапрос prefers-color-scheme работает как в SwiftUI.
        func apply(_ colorScheme: ColorScheme, to web: WKWebView) {
            let next: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
            guard next != scheme else { return }
            scheme = next
            web.overrideUserInterfaceStyle = next
        }

        func render(_ html: String, in web: WKWebView) {
            let key = "\(parent.fill)|\(parent.interactive)|\(html)"
            guard key != loadedKey else { return }
            loadedKey = key
            let document = EiosWebStyle.document(html, inline: !parent.fill, interactive: parent.interactive)
            // Страница появляется мягко: без вспышки пустого белого листа.
            if !UIAccessibility.isReduceMotionEnabled { web.alpha = 0 }
            expectingLoad = true
            web.loadHTMLString(document, baseURL: AppConfig.nativeAPIBase)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if UIAccessibility.isReduceMotionEnabled { webView.alpha = 1 }
            else {
                UIView.animate(withDuration: 0.22) { webView.alpha = 1 }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            webView.alpha = 1
            expectingLoad = false
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            webView.alpha = 1
            expectingLoad = false
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            webView.alpha = 1
            loadedKey = ""
            render(parent.html, in: webView)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let href = navigationAction.request.url?.absoluteString ?? ""
            // Разрешаем только собственную загрузку страницы (первую после loadHTMLString);
            // любое другое обращение — это нажатая ссылка, её разбирает экран.
            if expectingLoad {
                expectingLoad = false
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            guard !href.isEmpty, href != "about:blank" else { return }
            parent.onLink?(.external(href: href))
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "timora", let body = message.body as? [String: Any] else { return }
            let text = { (key: String) in body[key] as? String }
            let number = { (key: String) in (body[key] as? String).flatMap(Int.init) ?? body[key] as? Int }
            switch body["kind"] as? String {
            case "height":
                if !parent.fill, let value = body["value"] as? CGFloat { parent.height = min(max(value, 8), 4000) }
            case "file":
                parent.onLink?(.file(href: text("href") ?? "", name: text("name") ?? ""))
            case "module":
                if let cm = number("cm") { parent.onLink?(.module(cm: cm, mod: text("mod") ?? "")) }
            case "course":
                if let id = number("id") { parent.onLink?(.course(id: id)) }
            case "external":
                if let href = text("href"), !href.isEmpty { parent.onLink?(.external(href: href)) }
            case "check":
                if let name = text("name"), !name.isEmpty { parent.onLink?(.submit(name: name)) }
            case "focus":
                parent.onFocus?()
            default:
                break
            }
        }
    }
}

// MARK: - Внешние ссылки

/// Встроенный браузер: внешняя ссылка открывается поверх приложения, не переключая в Safari.
struct TimoraSafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.dismissButtonStyle = .close
        return controller
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
