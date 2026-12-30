/// The calendar date of [date] as `YYYY-MM-DD`, in [date]'s own time zone;
/// pass UTC for a UTC date.
String isoDate(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';
