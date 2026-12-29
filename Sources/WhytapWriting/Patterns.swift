// Protect technical text and detect word boundaries in English and Russian.
import Foundation

enum Pattern {
    static let basic = try! NSRegularExpression(pattern: #"[a-zA-Zа-яА-ЯёЁ]+(?:['’][a-zA-Z]+)?"#)
    static let groups = try! NSRegularExpression(pattern: #"\S+"#)
    static let url = try! NSRegularExpression(
        pattern: #"(?i)(?:[a-z][a-z0-9+.-]*://|www\.|https?[:/])\S*|[a-z0-9-]+\.(?:[a-z]{2,24})(?:\.\w+)*\b"#)
    static let command = try! NSRegularExpression(
        pattern:
            #"(?im)^[ \t]*(?:(?:[$%>]\s+|sudo\s+)?(?:git|npm|npx|pip\d?|yarn|bash|curl|ssh|brew|swift|cargo|uv|docker|python3?)\s+)(?:-[^ \t]+|add|push|clone|pull|checkout|status|commit|reset|diff|log|run|checkout|rebase|stash|cherry-pick|switch|branch|build|test|install|start|version|set|config|fetch|merge|rm|init|remote|show|revert|ci|exec|create|ps)\b[^\n]*"#
    )
    static let lock = try! NSRegularExpression(
        pattern:
            #"\x60\x60\x60[\s\S]*?(?:\x60\x60\x60|\z)|\x60[^\x60\n]*(?:\x60|$)|\S*[@_=/\d#]\S*|(?<!\S)(?:--?\w|[.~]\w)\S*|(?<!\S)[A-Za-z]+(?:[.:][a-zA-Z]+)+\S*|[A-Za-z]+\([^\n)]*\)|<[^<> \n]+>|[a-zA-Z][a-z]{1,}[A-Z][A-Za-z]*|[^\s]*\w[-‑–]\w[^\s]*"#
    )
    static let source = try! NSRegularExpression(
        pattern:
            #"(?im)^[ \t]*(?:(?:[$%>]\s+|sudo\s+)?(?:cd|ls|cat|touch|mkdir|rmdir|rm|mv|cp|ln|grep|rg|echo|printf|chmod|chown|kill|killall|export|source|defaults|curl|wget|ssh|scp|pip3?|brew|uv|docker|python3?|bash|zsh|sh)\s+\S|(?:let|var|const|func|fn|def|class|import|from|guard)\s+\w+[ \t]*(?::|=\s*|\(|\{|import\b|\.)|(?:if|while|for|switch|return|print|assert)\s*\(|(?:select|insert|update|delete|create|alter|drop)\b[^\n]{1,512}\b(?:from|into|set|table|where)\b|(?:[a-z_$]\w*\.)*[a-z_$]\w*[ \t]*(?:[+*/:-]?=[^=]|=>|==)|[a-z]+:\\|(?:\.{1,2}/|~/)\S+)[^\n]*"#
    )
    static let pathlike = try! NSRegularExpression(
        pattern: #"(?:[a-zA-Z]:\\|[^\s\\]*\\[^\s\\]*\\)\S*|\|[^\n]*\|[^\n]*"#)
    static let words = try! NSRegularExpression(pattern: #"[a-zA-Z]+(?:'[a-zA-Z]+)?|[а-яёА-ЯЁ]+"#)
    static let suffix = try! NSRegularExpression(pattern: #"([a-zа-яё])\1{2,}\z"#)
    static let stretched = try! NSRegularExpression(pattern: #"([a-zа-яё])\1{3,}"#)
    static let laugh = try! NSRegularExpression(pattern: #"^(?:ах|ха|хе|ha|he|lo){2,}[ахеahl]*\z"#)
    static let combining = try! NSRegularExpression(pattern: #"\S*\p{M}\S*"#)
    static let syntax = try! NSRegularExpression(
        pattern:
            #"(?m)^[ \t]*(?:[$%>][ \t]+|[{\[]\s*["{\[]|["'][^"'\n]{1,128}["'][ \t]*:|(?:git|pnpm|yarn|npx|npm|cargo|composer|pipx|deno|node|make[ \t]+(?:build|test|clean|release|install|all|dist|run|lint|dev|check|format)\b(?=\s)|cmake|gradle|mvn|rsync|ffmpeg|poetry|terraform|kubectl|docker-compose|jq|sed|awk|chmod|chown|apt|apt-get|dnf|xargs|find(?=[ \t]+[.~/\-])|tar|zip|unzip|which|whoami|alias|git-lfs|java|javac|xcrun|xcodebuild|go[ \t]+(?:test|run|build|get|env|install|mod|fmt|vet|tool|generate|list|work|version)|swift[ \t]+(?:test|build|package|run|format))[ \t]+\S)[^\r\n]*|\$[\w{][^\s]*|(?<!\S)[A-Za-z_][a-zA-Z0-9_]{0,60}:\w\S*|[{\[]\s*"(?:[^"\r\n\\]|\\.)*"\s*[:,][^\r\n]*"#
    )
    static let greet = Set(["здравствуй", "здравствуйте", "привет", "хай"])
    static let follow = Set([
        "брат", "вы", "давай", "друг", "как", "коллеги", "мир", "можете", "можешь", "подскажи", "ребята", "скажи", "ты",
        "что", "я",
    ])
    static let that = Set([
        "вижу", "выяснилось", "думаю", "жаль", "здорово", "знаю", "кажется", "надеюсь", "написал", "оказалось",
        "получается", "получилось", "помню", "понимаю", "понял", "понятно", "похоже", "рад", "рада", "сказал",
        "сказала", "сказать", "слышал", "спасибо", "считаю", "уверен", "уверена",
    ])
    static let wish = Set(["важно", "главное", "надо", "нужно", "прошу", "хотел", "хотела", "хотелось", "хочу"])
    static let ask = Set([
        "объясни", "подскажи", "подскажите", "покажи", "посмотри", "проверь", "расскажи", "скажи", "скажите",
    ])
}
