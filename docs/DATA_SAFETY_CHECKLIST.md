# Чек-лист 5 точек сохранности данных (Lumio)

При добавлении **любого нового поля или сущности** (в `Product`, `Sale`, `Expense`, `Customer`, `StockInRecord`, `ShopDataSnapshot` и др.) обязательно проверьте все 5 точек ниже, иначе данные могут потеряться при обновлении, синхронизации или бэкапе.

## 1. Модель (`lib/models/*.dart`)
- `fromJson` обязан безопасно обрабатывать `null` и отсутствующие ключи (для старых записей и старых бэкапов).
- `toJson` и `copyWith` должны включать новое поле.

## 2. Хранилище SQLite (`lib/services/sqlite_inventory_storage.dart`)
- Если добавлена новая колонка или таблица:
  - поднять `schemaVersion`;
  - добавить `ALTER TABLE ... ADD COLUMN ...` или `CREATE TABLE IF NOT EXISTS ...` в `onUpgrade`;
  - **никогда** не использовать `DROP TABLE` на пользовательских таблицах.
- Проверить запись и чтение поля в `save()` и `_loadFromDatabase()`.

## 3. Контроллер состояния (`lib/state/shop_controller.dart`)
- Добавить поле в `_applySnapshot(...)` и `createBackupSnapshot()`.
- Если поле локальное на товаре (не хранится в колонках Google Таблицы) — обязательно сохранить его в `applySyncedProducts(...)`, иначе фоновая синхронизация с таблицей молча его обнулит.

## 4. Локальный и облачный бэкап (`export_service.dart`, `google_sheets_service.dart`)
- Убедиться, что поле попадает в `ExportService.buildBackupJson` / `parseBackupJson`.
- Убедиться, что поле попадает в `GoogleSheetsService.buildBackupSectionJsons` / `parseSnapshotFromSections`.

## 5. SQL Lakehouse (`lib/services/lakehouse_service.dart`)
- В каждую строку таблиц (`lake_products`, `lake_sales`, `lake_expenses` и т.д.) передавать **только SQLite-примитивы**: `null`, `int`, `double`, `String`.
- Никаких ссылок на методы (`Closure`), `DateTime`, `bool` или вложенных `Map`/`List` без сериализации.

## Обязательная проверка перед коммитом
```bash
flutter analyze
flutter test test/data_safety_checklist_test.dart test/persistence_migration_test.dart test/lakehouse_test.dart test/bugfixes_regression_test.dart
```
- Замороженный слепок `test/fixtures/golden_legacy_backup_v1.json` **нельзя** менять под новые фичи.
- При `git push` автоматически срабатывает хук `.githooks/pre-push` (`flutter analyze && flutter test`), а на GitHub — workflow `.github/workflows/flutter_ci.yml`.

## Перед установкой нового APK на рабочий телефон
1. **Резервная копия вне телефона**: в приложении нажмите «Сохранить копию вне телефона» и отправьте `.json` в Telegram «Избранное» или Google Диск (восстановление занимает 10 секунд).
2. **Проверка «холодного перезапуска»**: после установки APK внесите небольшую тестовую правку, полностью смахните приложение из списка недавних и откройте снова — убедитесь, что правка сохранилась и приложение не зависло на загрузке.

