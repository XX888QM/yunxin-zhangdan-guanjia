# Yunxin Bill Manager (云鑫账单管家)

[简体中文](README.md) | English

[Download on the App Store](https://apps.apple.com/app/id6790917944) (the app interface is in Simplified Chinese)

Yunxin Bill Manager is an offline iOS app for recording bills and getting local payment reminders. It covers credit card bills as well as everyday bills such as rent and phone plans. You enter a bill once; the app creates each period on your device, works out the outstanding amount and status, and reminds you with local iOS notifications.

## Features

- **To-do (待办)** shows the next due date, the amount still owed and the state of the due-day reminder, followed by this month's outstanding total, the number of settled bills and anything overdue. "This month in detail" covers the repayment budget, categories and a six-month trend. Bills are grouped into "Handle first", "Due within 7 days" and "Later this month". You can record a full or partial payment, then review, edit or undo it.
- **Bills (账单)** can be browsed by bill or on a calendar, searched by name, last digits or note, and filtered by status and category. **Me (我的)** holds notifications, backup and restore, large-text mode, themes and app lock, plus an interest-free period estimator and feedback.
- Each category has its own form and icon: credit card, mortgage, car loan, rent, phone plan, reminders without an amount, broadband, property fees, insurance, utilities, buy now pay later, social insurance, tuition and custom bills. A new monthly bill asks for the day of the month and previews the first date and reminder. Days 29–31 fall back to the last day of shorter months.
- Bills can occur once, monthly, every 2–11 months or yearly. Credit card amounts are entered per period by default, or fixed if you prefer.
- Every period is a separate record. The app fills in all periods up to today and up to 12 future ones. An unpaid old period never blocks later ones.
- Repeating bills can have a total number of periods, for instalments and loans. No new periods are created after the last one.
- Changing the due date keeps this month's unpaid period and never produces two periods in one month. Edits only replace future periods you have not touched; history, overdue, partly paid, settled, edited and skipped periods stay as they are.
- A single period's bill and payment records can be edited directly. Stopping a bill removes untouched future periods and keeps the rest. A stopped bill can be resumed from the current day. Deletion always asks for confirmation.
- Upcoming due dates take priority, alongside early and overdue reminders for the current period. When space is limited, the app reduces repeat notices to cover more due dates across bills. If some due dates still have no reminder, the app tries to prompt you to open it a day ahead. Early notice can be 1–10 days. Overdue notices can be daily, every two days, three times a day or off.
- If you apply a new reminder time that has already passed today, pending reminders for bills due today keep their original time. Check **To-do** for the scheduled time.
- With a statement day set, the app reminds you to enter the amount on that day and 1 and 3 days later. Saving the amount and recording full payment happen in a single save.
- From a notification you can snooze for an hour or until tomorrow, record full payment, enter an amount or mark an item as done. Actions that change records require the device to be unlocked, and outdated actions cannot overwrite newer records.
- Home Screen and Lock Screen widgets show overdue bills and bills due within 7 days. They only read a redacted snapshot, never the main database.
- Amounts are hidden in notifications by default, and names can be hidden too. iOS limits pending notifications, and Focus, notification summaries and system settings can still affect delivery.
- A bank text message or a bill screenshot can be recognised on the device to pre-fill the amount, minimum payment and due date, which you confirm before saving.
- Backups are local JSON files, exported manually or written automatically to a folder you choose. Several phones can share one folder without overwriting each other. Restoring shows a preview first.
- Optional app lock with Face ID, Touch ID or the device passcode, a privacy cover in the app switcher, an in-app privacy policy and one-tap deletion of all local data.

## What's new

**1.0.15**

- Applying a reminder time that has already passed today keeps today's pending due-day reminders. More upcoming due dates across bills take priority over repeat notices.
- Partial payments update the outstanding amount. Settling a bill cancels due-day, overdue and snoozed reminders for that period.
- The app checks for date conflicts when you change how a bill repeats. It flags next-period or conditional extension dates in text messages and screenshots, and asks you to check ambiguous dates when restoring older backups.

**1.0.14**

- The notifications page only shows the on/off state and the next reminder, and points out recent reminders that could not be scheduled.
- Due-day reminders for the current and next period of every bill come first. Fixed a crash during background rescheduling. Notifications can be snoozed until tomorrow.
- Fixed bills being lost or duplicated after changing the due date, edits to one-time bills not applying after they were due, and wrong amounts recognised from screenshots and text messages.
- Restoring from a backup works on iOS 26 and from the welcome page. Automatic backup failures are reported.
- Stopped bills can be resumed, the monthly detail lists every bill, and unsaved input survives the app lock.
- Due dates and reminders always use Beijing time (UTC+8).

**1.0.12**

- Three tabs: To-do, Bills and Me. Statistics moved into the monthly detail.
- Large-text mode applies to the whole app, including sheets.
- New bill detail page, separate notification and backup pages, and consistent counts in widgets.

**1.0.11**

- Record payments, enter amounts and undo from notifications.
- New categories, including reminders without an amount.
- Due dates can be set as "N days after the statement day".
- Text message and screenshot recognition, automatic backup and the interest-free period estimator.

## Privacy and scope

- No account, no server, no ads, no analytics SDK. User data is not uploaded, shared or sold.
- All data is entered by the user and stored on the device with SwiftData. The app may store bill names, amounts, dates, notes, phone numbers, broadband accounts, policy numbers, payees, the last digits of accounts and other reference details you type in.
- The app does not connect to banks, email or text messages and does not fetch bills automatically.
- It does not make payments or transfers and offers no card applications, loans, credit reports or investment services.
- It does not store full card numbers, CVVs, passwords or verification codes. Reference details are masked on screen and never included in notifications.
- Exported backups may contain the details you entered. If you save them to iCloud Drive, email or elsewhere, that service handles the file.
- Database upgrades use versioned schema migrations. A failed migration never deletes the old store or replaces it with an empty one.

## Requirements

- iOS 17.0 or later
- macOS with Xcode 27.3
- XcodeGen 2.45.4 (`Scripts/ci.sh` checks for this exact version)

Built with SwiftUI, SwiftData, UserNotifications and LocalAuthentication. No third-party dependencies.

## Getting started

```bash
xcodegen generate --spec project.yml
xcodebuild build \
  -project CreditCardManager.xcodeproj \
  -scheme CreditCardManager \
  -destination "generic/platform=iOS Simulator"
```

Then open `CreditCardManager.xcodeproj` in Xcode and run it on an iOS 17+ simulator, or on an iPhone with your own signing set up.

## Documentation

- `docs/DEVELOPMENT.md`: building, testing and development conventions (in Chinese)

## License

Required Notice: Copyright (c) 2026 XX888QM (https://github.com/XX888QM/yunxin-zhangdan-guanjia)

The source is available, but commercial use is not allowed. The code is licensed under the [PolyForm Noncommercial License 1.0.0](LICENSE): you may use, change and share it for noncommercial purposes, and copies must include the license and the notice above. Interface icons come from Lucide; see `CreditCardManager/Resources/Lucide-LICENSE.txt`.

The name "云鑫账单管家" and the app icon are not covered by the license. If you build or distribute your own version, use your own name, icon, bundle ID, App Group and development team.
