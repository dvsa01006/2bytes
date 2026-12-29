# Contributing to 2bytes

[English](#english) · [Русский](#русский)

## English

We welcome bug reports, translations, documentation, tests, new features and research on controller compatibility. You can contribute without owning a controller.

### Report a bug or suggest a feature

Open a GitHub issue. For a bug, include the app and macOS versions, the controller edition, known firmware versions, connection type, steps to reproduce, expected result and actual result. For a feature, describe what you want to do and how you would check that it works.

Keep serial numbers, personal paths, raw logs, memory dumps, firmware, private builds and third-party artwork out of issues and pull requests. Share only short, redacted excerpts when needed. If a write fails, do not repeat it just to collect evidence.

### Submit a change

1. Fork the repository and create a branch from the default branch. Keep each pull request focused on one change.
2. Update the English and Russian text when changing the interface or documentation. Include a regression test for bug fixes where possible.
3. On an Apple silicon Mac with macOS 14 or later and Xcode Command Line Tools, run the following from the repository root.

   ```sh
   bash test.sh
   bash build.sh build
   ```

   The default tests use a simulator and skip cases that require external firmware or a private backup. The default build omits firmware and locks dongle writes. No hardware flashing is required to contribute.
4. Open a pull request against the original repository. Explain the change, list tests run and skipped, and distinguish simulated results from hardware observations. Include screenshots for visual changes when useful.

For changes to firmware writes, explain the affected memory ranges and recovery after interruption. Test unsupported devices, wide erases, lost replies and interrupted writes. Check that the loader, settings and other firmware area remain intact.

Submit only work you have the right to share under the [MIT License](LICENSE). Third-party firmware and artwork remain outside this license.

## Русский

Присылайте сообщения об ошибках, переводы, документацию, тесты, новые функции и результаты проверки совместимости. Участвовать можно и без геймпада.

### Сообщить об ошибке или предложить функцию

Создайте задачу в GitHub Issues. Для ошибки укажите версии приложения и macOS, модель геймпада, известные версии прошивок, способ подключения, шаги воспроизведения, ожидаемый и фактический результат. Для новой функции опишите, что хотите сделать и как проверить результат.

Не публикуйте серийные номера, личные пути, полные журналы, копии памяти, прошивки, приватные сборки и чужие изображения. При необходимости приведите короткий фрагмент журнала без личных данных. Если запись завершилась ошибкой, не повторяйте её только ради отчёта.

### Предложить изменения

1. Создайте свою копию репозитория через Fork и новую ветку от основной. Посвятите каждый pull request одному изменению.
2. При изменении интерфейса или документации обновите английский и русский тексты. По возможности добавьте тест, который воспроизводит исправленную ошибку.
3. На Mac с Apple Silicon, macOS 14 или новее и Xcode Command Line Tools выполните из корня репозитория следующие команды.

   ```sh
   bash test.sh
   bash build.sh build
   ```

   По умолчанию тесты работают на имитаторе и пропускают сценарии, требующие внешних прошивок или личной резервной копии. Обычная сборка не содержит прошивок, запись в донгл заблокирована. Прошивать устройство для участия в проекте не требуется.
4. Откройте pull request в исходный репозиторий. Опишите изменения, перечислите пройденные и пропущенные проверки. Отдельно укажите результаты на имитаторе и реальном устройстве. Для изменений интерфейса можно приложить скриншоты.

Если меняете механизм записи прошивок, укажите затронутые области памяти и порядок восстановления после обрыва. Проверьте неподдерживаемые устройства, широкое стирание, потерю ответа и прерывание записи. Убедитесь, что загрузчик, настройки и соседняя прошивка остались целыми.

Присылайте только материалы, которые вправе распространять под [лицензией MIT](LICENSE). На сторонние прошивки и изображения эта лицензия не распространяется.
