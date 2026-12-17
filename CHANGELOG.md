# Hemlock Forever changelog

## 1.2.3 — 17 December 2026

### Fixed

- Poison vendor buttons now appear even when merchant stock or item data loads late.
- Fixed the anchor error when right-clicking the minimap icon or a vendor button.
- Closing a merchant window now cancels pending automatic purchases for that visit. Repeated merchant updates no longer trigger duplicate orders.
- Loading buttons no longer resets hidden-button preferences.
- Fixed purchase tracking when supplies arrive in separate bag updates or a purchase cannot start.

### Performance

- Bag updates now check queued reagents instead of scanning the vendor’s entire inventory.
