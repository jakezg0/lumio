# Lumio ↔ Kaspi Магазин — 24/7 Сервер на Cloudflare Workers (Бесплатно)

Этот Worker работает **круглосуточно 24/7** на бесплатном тарифе Cloudflare Workers (100 000 запросов в день, Cron каждые 5 минут):
- Каждые 5 минут сам опрашивает **Kaspi Merchant API v2** и сохраняет заказы, даже если телефон выключен.
- **Защита от оверселлинга:** сразу вычитает заказанные на Kaspi позиции из XML-прайс-листа, пока телефон ещё не синхронизировался.
- Отдаёт прямую ссылку `https://<ваш-worker>.workers.dev/kaspi.xml` без редиректов для Кабинета продавца Kaspi.
- Хранит `KASPI_API_TOKEN` на сервере (на телефоне продавца токен Kaspi не хранится).
- Опционально присылает мгновенные уведомления о заказах и отменах в **Telegram**.

---

## Быстрый запуск за 5 минут (через терминал)

1. Установите/авторизуйте Wrangler (нужен бесплатный аккаунт на [dash.cloudflare.com](https://dash.cloudflare.com)):
   ```bash
   cd cloudflare_worker
   npx wrangler login
   ```
2. Создайте KV-хранилище:
   ```bash
   npx wrangler kv namespace create KASPI_KV
   ```
   Скопируйте выданный `id` и вставьте его в `wrangler.toml` вместо `REPLACE_WITH_YOUR_KV_NAMESPACE_ID`.
3. Задайте секреты (токен Kaspi берётся в Кабинете продавца Kaspi → *Настройки → Токен API*):
   ```bash
   npx wrangler secret put KASPI_API_TOKEN
   npx wrangler secret put FEED_SECRET
   ```
   *(Опционально — уведомления в Telegram)*:
   ```bash
   npx wrangler secret put TELEGRAM_BOT_TOKEN
   npx wrangler secret put TELEGRAM_CHAT_ID
   ```
4. Опубликуйте Worker:
   ```bash
   npx wrangler deploy
   ```
   Cloudflare выдаст адрес вида `https://lumio-kaspi-sync.<ваш-субдомен>.workers.dev`.

---

## Настройка в Lumio и Кабинете Kaspi

1. В **Lumio** откройте *Настройки → Kaspi Магазин*:
   - Выберите режим **«24/7 Сервер (Worker)»**.
   - Укажите **URL Worker**: `https://lumio-kaspi-sync.<ваш-субдомен>.workers.dev`
   - Укажите **Секрет (`X-Feed-Secret`)**: тот же, что задали в `FEED_SECRET`.
   - Заполните **Merchant ID** и **ID склада** (обычно `PP1`).
   - Включите автообновление XML и автозагрузку заказов, нажмите **«Сохранить»**.
   - Нажмите **«Проверить сервер»**, затем **«Отправить XML»**.
2. В **Кабинете продавца Kaspi** (*Товары → Загрузить прайс-лист → Автоматическая загрузка*):
   - Вставьте ссылку: `https://lumio-kaspi-sync.<ваш-субдомен>.workers.dev/kaspi.xml`
   - Готово! Kaspi будет забирать свежие цены и остатки автоматически, а Cron каждые 5 минут будет забирать заказы и защищать остатки 24/7.
