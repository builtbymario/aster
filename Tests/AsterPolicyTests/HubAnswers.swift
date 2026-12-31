// Written by services/hub/testing/record.mjs. Do not edit: run it again.

/// One request of the Mac client and what a real Hub answered.
struct HubExchange: Sendable {
    var method: String, path: String, status: Int, etag: String, request: String, answer: String
}

enum HubAnswers {
    static let all = [
        HubExchange(method: "GET", path: "/v1/info", status: 200, etag: #""#, request: #"""
        
        """#, answer: #"""
        {"name":"Café & Compañía / «Norte»","version":"1.0.0","sso":false,"enrollment":["code"]}
        """#),
        HubExchange(method: "POST", path: "/v1/enroll", status: 200, etag: #""#, request: #"""
        {"code":"ABCD-EFGH-JKMN","device":{"name":"Mac de Ana","platform":"macOS","app_version":"1.0"}}
        """#, answer: #"""
        {"token":"token-1","expires":"2027-04-01T09:00:00Z","user":{"id":"78018f71-8fbd-45a9-aea2-b6f80dc4ad82","name":"Ana Ruiz","email":"ana@empresa.example","team":"Ventas"},"organization":{"id":"309a8261-2b72-4f42-8115-ca3890d18625","name":"Café & Compañía / «Norte»"},"policy_key":"b1YGtw8ce1B5CGLl4bdroEH8cd+UKtUU/PuWR1e1maE="}
        """#),
        HubExchange(method: "GET", path: "/v1/policy", status: 200, etag: #""G7Aq9B7YN0mbvRCa0dFB-aoECmy""#, request: #"""
        
        """#, answer: #"""
        {"policy":{"blockedModels":["*/*-mini"],"allowPersonalKeys":false,"allowMacControl":false,"blockedApps":["com.example.banco"],"blockedWebHosts":["*.juegos.example"],"maximumAutonomy":"ask","redactPersonalData":true,"monthlyBudgetUSD":40.5,"retentionDays":365,"organization":"Café & Compañía / «Norte»","hubURL":"http://localhost:8080"},"issued":"2027-01-01T00:00:00Z","expires":"2027-01-08T00:00:00Z","version":1798794001,"payload":"{\"policy\":{\"blockedModels\":[\"*/*-mini\"],\"allowPersonalKeys\":false,\"allowMacControl\":false,\"blockedApps\":[\"com.example.banco\"],\"blockedWebHosts\":[\"*.juegos.example\"],\"maximumAutonomy\":\"ask\",\"redactPersonalData\":true,\"monthlyBudgetUSD\":40.5,\"retentionDays\":365,\"organization\":\"Café & Compañía / «Norte»\",\"hubURL\":\"http://localhost:8080\"},\"issued\":\"2027-01-01T00:00:00Z\",\"expires\":\"2027-01-08T00:00:00Z\",\"version\":1798794001,\"user\":\"78018f71-8fbd-45a9-aea2-b6f80dc4ad82\",\"organization\":{\"id\":\"309a8261-2b72-4f42-8115-ca3890d18625\",\"name\":\"Café & Compañía / «Norte»\"}}","signature":"5p8S8G5HaeaZW7P5s6FkSdma2bugvRQDjXMigveBlGca9YZqpdpLSWAGU+f++zbC/YJnloeq6nLKXn3M+lC4Ag=="}
        """#),
        HubExchange(method: "GET", path: "/v1/policy", status: 304, etag: #""G7Aq9B7YN0mbvRCa0dFB-aoECmy""#, request: #"""
        
        """#, answer: #"""
        
        """#),
        HubExchange(method: "POST", path: "/v1/token/refresh", status: 200, etag: #""#, request: #"""
        
        """#, answer: #"""
        {"token":"token-2","expires":"2027-04-01T09:00:00Z"}
        """#),
        HubExchange(method: "POST", path: "/v1/audit", status: 200, etag: #""#, request: #"""
        {"events":[{"id":"1","date":"2027-01-01T09:00:00Z","action":"tool.run","actor":"aster","target":"web","outcome":"ok","detail":{"host":"empresa.example"}}]}
        """#, answer: #"""
        {"accepted":1,"duplicates":0}
        """#),
        HubExchange(method: "POST", path: "/v1/responsibilities", status: 200, etag: #""#, request: #"""
        {"id":"0B6F7C1E-4C1B-4F0A-9C55-0123456789AB","title":"Licitaciones","brief":"Avísame de plazos nuevos en https://web.example/obras.","trigger":{"adaptive":{"minimum":1800,"maximum":86400}},"autonomy":"observe","enabled":true,"created":"2027-01-01T09:00:00Z","notes":"","scope":{"people":[],"words":["plazo"],"weekdays":[],"monthDays":[],"moreTimes":[]}}
        """#, answer: #"""
        {"id":"0B6F7C1E-4C1B-4F0A-9C55-0123456789AB","title":"Licitaciones","brief":"Avísame de plazos nuevos en https://web.example/obras.","trigger":{"adaptive":{"minimum":1800,"maximum":86400}},"autonomy":"observe","enabled":true,"created":"2027-01-01T09:00:00Z","notes":"","scope":{"people":[],"words":["plazo"],"weekdays":[],"monthDays":[],"moreTimes":[]},"nextRun":"2027-01-01T09:00:00Z","sources":["https://web.example/obras"]}
        """#),
        HubExchange(method: "GET", path: "/v1/responsibilities", status: 200, etag: #""#, request: #"""
        
        """#, answer: #"""
        {"responsibilities":[{"id":"0B6F7C1E-4C1B-4F0A-9C55-0123456789AB","title":"Licitaciones","brief":"Avísame de plazos nuevos en https://web.example/obras.","trigger":{"adaptive":{"minimum":1800,"maximum":86400}},"autonomy":"observe","enabled":true,"created":"2027-01-01T09:00:00Z","notes":"","scope":{"people":[],"words":["plazo"],"weekdays":[],"monthDays":[],"moreTimes":[]},"lastRun":"2027-01-03T09:00:00Z","nextRun":"2027-01-03T10:00:00Z","sources":["https://web.example/obras"]}]}
        """#),
        HubExchange(method: "GET", path: "/v1/feed", status: 200, etag: #""#, request: #"""
        
        """#, answer: #"""
        {"cards":[{"id":"2AAF585E-8060-40F1-808A-DE5A392AABFB","kind":"update","title":"Novedades en web.example","body":"Plazo hasta el 5 de mayo","actions":[],"importance":0.4,"state":"open","responsibility":"0B6F7C1E-4C1B-4F0A-9C55-0123456789AB","sources":[{"title":"web.example","url":"https://web.example/obras"}],"fingerprint":"hub|0B6F7C1E-4C1B-4F0A-9C55-0123456789AB|zU3GsgetzN3L","created":"2027-01-03T09:00:00Z","why":"Lo ha visto Lumi en el Hub al revisar «Licitaciones»."}]}
        """#),
        HubExchange(method: "POST", path: "/v1/feed/2aaf585e-8060-40f1-808a-de5a392aabfb", status: 200, etag: #""#, request: #"""
        {"state":"done"}
        """#, answer: #"""
        {}
        """#),
        HubExchange(method: "POST", path: "/v1/responsibilities", status: 400, etag: #""#, request: #"""
        {"id":"1B6F7C1E-4C1B-4F0A-9C55-0123456789AB","title":"Licitaciones","brief":"Sin dirección","trigger":{"adaptive":{"minimum":1800,"maximum":86400}},"autonomy":"observe","enabled":true,"created":"2027-01-01T09:00:00Z","notes":"","scope":{"people":[],"words":["plazo"],"weekdays":[],"monthDays":[],"moreTimes":[]}}
        """#, answer: #"""
        {"error":{"code":"invalid_input","message":"Añade al menos una dirección web en el encargo: es lo que Lumi mirará desde el Hub."}}
        """#),
        HubExchange(method: "DELETE", path: "/v1/responsibilities/0b6f7c1e-4c1b-4f0a-9c55-0123456789ab", status: 200, etag: #""#, request: #"""
        
        """#, answer: #"""
        {}
        """#),
    ]
}
