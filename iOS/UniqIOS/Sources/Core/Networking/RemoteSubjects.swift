import Foundation

/// Названия предметов, корпусов и типов занятий на языке интерфейса: готовые переводы лежат на сервере (translate.py),
/// новые он делает моделью. Это открытые данные расписания — личные тексты (заметки, ФИО, оценки) сюда не уходят:
/// переводятся только строки, которые экран явно пометил как название предмета (Tr.subject).
enum RemoteSubjects {
    private struct Response: Decodable { let items: [String: String] }

    /// До 60 названий за запрос, как на Android и в мини-аппе. Сбой сети — просто без перевода: остаётся русское название.
    static func install(client: TimoraAppClient = .shared) {
        Tr.remote = { lang, texts in
            let batch = Array(texts.prefix(60))
            guard !batch.isEmpty,
                  let response: Response = try? await client.post("translate", ["lang": lang, "texts": batch],
                                                                  timeout: 25, prefix: "api/mini/") else { return [:] }
            return response.items.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
    }
}
