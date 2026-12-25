using TimeFix.Server.CalDav;

namespace TimeFix.Server.Tests;

public class IcsInspectorTests
{
    private static long Ms(int y, int m, int d, int h = 0) =>
        new DateTimeOffset(y, m, d, h, 0, 0, TimeSpan.Zero).ToUnixTimeMilliseconds();

    [Fact]
    public void Utc_event_bounds_include_slack()
    {
        var s = IcsInspector.Inspect(Dav.Event("u", "20261110T090000Z", "20261110T100000Z"));
        Assert.Equal("u", s.Uid);
        Assert.Equal("VEVENT", s.ComponentType);
        Assert.Equal(Ms(2026, 11, 9, 19), s.FirstStartMs);
        Assert.Equal(Ms(2026, 11, 11, 0), s.LastEndMs);
    }

    [Fact]
    public void All_day_event_defaults_to_one_day()
    {
        var s = IcsInspector.Inspect(
            "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:d\r\nDTSTART;VALUE=DATE:20261111\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n");
        Assert.Equal(Ms(2026, 11, 12, 14), s.LastEndMs);
    }

    [Fact]
    public void Infinite_recurrence_is_unbounded_and_overrides_are_accepted()
    {
        var ics = "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:r\r\nDTSTART:20260105T090000Z\r\nDTEND:20260105T100000Z\r\n" +
                  "RRULE:FREQ=WEEKLY\r\nBEGIN:VALARM\r\nTRIGGER:-PT10M\r\nUID:alarm-uid\r\nEND:VALARM\r\nEND:VEVENT\r\n" +
                  "BEGIN:VEVENT\r\nUID:r\r\nRECURRENCE-ID:20260112T090000Z\r\nDTSTART:20260112T110000Z\r\n" +
                  "DTEND:20260112T120000Z\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
        var s = IcsInspector.Inspect(ics);
        Assert.Equal("r", s.Uid);
        Assert.Null(s.LastEndMs);
    }

    [Fact]
    public void Undated_todo_matches_any_range()
    {
        var s = IcsInspector.Inspect("BEGIN:VCALENDAR\r\nBEGIN:VTODO\r\nUID:t\r\nSUMMARY:x\r\nEND:VTODO\r\nEND:VCALENDAR\r\n");
        Assert.Equal("VTODO", s.ComponentType);
        Assert.Null(s.FirstStartMs);
        Assert.Null(s.LastEndMs);
    }

    [Theory]
    [InlineData("BEGIN:VEVENT\r\nUID:x\r\nEND:VEVENT\r\n")]
    [InlineData("BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n")]
    [InlineData("BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:a\r\nEND:VEVENT\r\nBEGIN:VEVENT\r\nUID:b\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n")]
    [InlineData("BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:a\r\nEND:VEVENT\r\nBEGIN:VTODO\r\nUID:a\r\nEND:VTODO\r\nEND:VCALENDAR\r\n")]
    [InlineData("BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:a\r\nEND:VCALENDAR\r\n")]
    [InlineData("BEGIN:VCALENDAR\r\nBEGIN:VFREEBUSY\r\nUID:a\r\nEND:VFREEBUSY\r\nEND:VCALENDAR\r\n")]
    public void Invalid_resources_are_rejected(string ics) =>
        Assert.Throws<InvalidCalendarDataException>(() => IcsInspector.Inspect(ics));

    [Fact]
    public void Folded_lines_are_unfolded()
    {
        var s = IcsInspector.Inspect(
            "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:very-long-\r\n uid\r\nDTSTART:20261110T090000Z\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n");
        Assert.Equal("very-long-uid", s.Uid);
    }

    private static IcsSummary InspectEvent(string lines) =>
        IcsInspector.Inspect(Dav.Ics($"BEGIN:VEVENT\nUID:e\n{lines}\nEND:VEVENT"));

    [Theory]
    [InlineData("DTSTART:20260105T090000Z\nRRULE:FREQ=DAILY;UNTIL=20260110T090000Z\nRDATE:20261118T090000Z")]
    [InlineData("DTSTART:20260105T090000Z\nRDATE;VALUE=PERIOD:20250101T000000Z/PT1H,20270101T000000Z/PT1H")]
    public void Extra_dates_make_the_bounds_unknown(string lines)
    {
        var s = InspectEvent(lines);
        Assert.Null(s.FirstStartMs);
        Assert.Null(s.LastEndMs);
    }

    [Fact]
    public void All_the_rules_of_an_event_count()
    {
        var s = InspectEvent("DTSTART:20260105T090000Z\nRRULE:FREQ=DAILY;UNTIL=20260110T090000Z\nRRULE:FREQ=DAILY;UNTIL=20261110T090000Z");
        Assert.True(s.LastEndMs > Ms(2026, 11, 10, 9));
        Assert.Null(InspectEvent("DTSTART:20260105T090000Z\nRRULE:FREQ=DAILY;UNTIL=20260110T090000Z\nRRULE:FREQ=DAILY").LastEndMs);
    }

    [Theory]
    [InlineData("DTSTART:20260105T090000Z\nDTEND:20260105T100000Z\nRRULE:FREQ=WEEKLY;UNTIL=99991231T235959Z")]
    [InlineData("DTSTART:20260105T090000Z\nDTEND:99991231T235959Z")]
    [InlineData("DTSTART;VALUE=DATE:99991231")]
    [InlineData("DTSTART:20260105T090000Z\nDURATION:P99999999W")]
    [InlineData("DTSTART:20260105T090000Z\nDURATION:PT99999999999999999999S")]
    [InlineData("DTSTART:20260105T090000Z\nDURATION:PT\u0661S")]
    public void Extreme_dates_never_end_too_early(string lines)
    {
        var s = InspectEvent(lines);
        Assert.True(s.LastEndMs is null || s.LastEndMs > Ms(9998, 1, 1), $"{s.LastEndMs}");
    }

    [Fact]
    public void The_year_one_is_a_valid_date() =>
        Assert.True(InspectEvent("DTSTART:00010101T000000Z\nDTEND:00010101T010000Z").FirstStartMs < Ms(2, 1, 1));

    [Theory]
    [InlineData("BEGIN:VCALENDAR\r\nMETHOD:PUBLISH\r\nBEGIN:VEVENT\r\nUID:a\r\nDTSTART:20260105T090000Z\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n", true)]
    [InlineData("BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:a\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n", false)]
    [InlineData("BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:a\r\nDTSTART:soon\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n", false)]
    public void Method_and_missing_start_are_rejected(string ics, bool breaksObjectRules) =>
        Assert.Equal(breaksObjectRules,
            Assert.Throws<InvalidCalendarDataException>(() => IcsInspector.Inspect(ics)).BreaksObjectRules);

    [Fact]
    public void A_large_folded_property_is_read_quickly()
    {
        // An attachment of 1 MB, in lines of 75 bytes, then in lines of one byte.
        foreach (var width in new[] { 74, 1 })
        {
            var folded = string.Concat(Enumerable.Repeat("\r\n " + new string('A', width), 1_000_000 / (width + 3)));
            var watch = System.Diagnostics.Stopwatch.StartNew();
            InspectEvent($"DTSTART:20260105T090000Z\nATTACH:{folded}");
            Assert.True(watch.Elapsed < TimeSpan.FromSeconds(3), $"Took {watch.Elapsed}");
        }
    }

    [Theory]
    [InlineData("a\u000Bb", "ab")]
    [InlineData("tab\tand\r\nline", "tab\tand\r\nline")]
    [InlineData("\U0001F389\u0000\uFFFF\uFFFE!", "\U0001F389!")]
    public void Characters_that_xml_cannot_hold_are_removed(string text, string expected) =>
        Assert.Equal(expected, IcsText.RemoveInvalidCharacters(text));

    [Fact]
    public void Written_components_are_folded_at_75_bytes_and_read_back()
    {
        var summary = "SUMMARY:" + string.Concat(Enumerable.Repeat("Été 🎉 ", 40));
        var calendar = IcsComponent.Parse(Dav.Ics($"BEGIN:VEVENT\nUID:f\n{summary}\nEND:VEVENT"));
        var text = calendar.ToString();
        Assert.All(text.Split("\r\n"), line => Assert.True(System.Text.Encoding.UTF8.GetByteCount(line) <= 75));
        Assert.Equal(summary, IcsComponent.Parse(text).Components[0].Property("SUMMARY")!.Line);
    }
}
