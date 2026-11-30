-- Reminders are opt-in independently of the icon badge. Existing clients
-- retain their local reminder until a new client explicitly registers one.
ALTER TABLE quiz_badge_devices ADD COLUMN reminder_hour INTEGER CHECK(reminder_hour BETWEEN 0 AND 23);
ALTER TABLE quiz_badge_devices ADD COLUMN reminder_minute INTEGER CHECK(reminder_minute BETWEEN 0 AND 59);
ALTER TABLE quiz_badge_devices ADD COLUMN reminder_time_zone TEXT;
ALTER TABLE quiz_badge_devices ADD COLUMN reminder_updated_at TEXT;
ALTER TABLE quiz_badge_devices ADD COLUMN last_reminder_day TEXT;
