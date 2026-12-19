/**
 * Rolls the date columns of each schedule tab: once a date is more than
 * AGE_WEEKS weeks past, its column is deleted and a new date is added at the
 * far end, so each tab keeps the same number of dates. The dates are a week
 * apart, so AGE_WEEKS, which the Options tab gives, is also how many columns
 * of passed dates are kept.
 *
 * Every setting that differs from one schedule to the next is read from the
 * spreadsheet's own Options tab, the same rows the emailer reads, so this
 * file is the same in every schedule and a copy cannot drift away from the
 * sheet it rolls:
 *
 *   TAB, or TAB-1, TAB-2, ...  the tabs to roll
 *   FIRST_DATE_COLUMN          the first column of dates, as a letter
 *   EMAIL_COLUMN               used to find the last person's row
 *   STATUS_TAB                 the tab the emailer records its checks in
 *   AGE_WEEKS                  weeks of passed dates to keep, one column
 *                              being one week (DEFAULT_AGE_WEEKS if absent)
 *
 * Option names are read as the emailer reads them: case is ignored and a
 * hyphen counts as an underscore, so "tab-1" and "TAB_1" are one row. A row
 * with a blank value is ignored, as is a first row whose column A says
 * Option. Nothing is rolled when a row this script needs is missing, rather
 * than falling back to a guess about a sheet it cannot see.
 *
 * Safety interlock: the emailer program writes the date it last checked each
 * schedule tab into the status tab, one row per tab, every day it runs. If
 * that date is more than STALE_DAYS old, this script leaves the tab alone --
 * otherwise a stopped emailer would let the schedule roll away from under
 * it. When the emailer runs again and sends, the script rolls as many times
 * as needed to catch up.
 *
 * A Static schedule has FIRST_JOB_COLUMN instead of FIRST_DATE_COLUMN; its
 * jobs recur weekly, so there are no dates to roll and the script says so.
 *
 * The spreadsheet gets a Schedule menu, from onOpen, which rolls the dates,
 * previews what rolling would do, or shows what the Options tab came to and
 * why each tab would or would not roll. The menu appears when the
 * spreadsheet is opened, so reload the tab after pasting a new copy in.
 *
 * MODIFIED is the date this file was last changed. A roll writes it into the
 * status tab, in a row of the script's own, and both menu reports name it, so
 * a spreadsheet can say which copy it is running -- the copies are pasted in
 * by hand, and nothing else distinguishes them. scriptModified returns it,
 * for running from the editor.
 *
 * Install: Extensions > Apps Script, paste this in, Save. Run "rollDates"
 * once to authorise it, then add a weekly trigger (Triggers > Add trigger >
 * rollDates > Time-driven > Week timer).
 */

//  The date this file was last changed, written by hand with every change to
//  it. A roll stamps it into the status tab and both menu reports name it, so
//  a spreadsheet can say which copy of the script is installed in it: the
//  copies are pasted in by hand, and nothing else would tell them apart.
var MODIFIED        = '2026-12-19';

//  The row the script keeps for itself in the status tab, apart from the rows
//  the emailer keeps for the schedule tabs.
var SCRIPT_ROW      = 'roll_dates.gs';

//  Two columns of the status tab, past the three the emailer writes, holding
//  the first and the last date the last roll deleted: for each schedule tab
//  the dates that tab lost, and on the script's own row the span of the whole
//  run. A roll that drops nothing leaves them, so they always say what was
//  last dropped rather than going blank on a quiet week.
var DROPPED_FIRST_COL = 4;   // column D
var DROPPED_LAST_COL  = 5;   // column E
var DROPPED_FIRST_HEAD = '1st date dropped';
var DROPPED_LAST_HEAD  = 'last date dropped';

var OPTIONS_TAB     = 'Options';
var DATE_ROW        = 1;   // row holding the dates
var FIRST_PERSON_ROW = 3;  // first row holding a person
var STALE_DAYS      = 7;   // stop rolling if no email for this long
//  Columns of passed dates to keep before rolling, one column being one
//  week, for a sheet whose Options tab has no AGE_WEEKS row.
var DEFAULT_AGE_WEEKS = 2;
var MAX_ROLLS       = 12;  // most columns to roll in one run

function onOpen() {
  SpreadsheetApp.getUi()
    .createMenu('Schedule')
    .addItem('Roll dates now', 'rollDatesFromMenu')
    .addItem('Show what rolling would do', 'previewRollDates')
    .addItem('Show settings', 'showSettings')
    .addToUi();
}

//  The first and the last date the roll in this execution deleted, across
//  every tab it rolled, for rolledDates to report. Apps Script forgets these
//  between executions, which is why they are written into the status tab as
//  well, and read back from it when nothing has rolled here.
var ROLL_RAN    = false;
var ROLL_FIRST  = null;
var ROLL_LAST   = null;

/** The date this copy of the script was last changed. */
function scriptModified() {
  return MODIFIED;
}

/**
 * The first and the last date rollDates deleted: {first: Date, last: Date},
 * both null when no date has ever been dropped. After a roll in this
 * execution it reports that roll; otherwise it reports the last one recorded
 * in the status tab, so it answers when run on its own from the editor.
 *
 * The two are the ends of the run, not a count: a roll that dropped one
 * column reports the same date twice.
 */
function rolledDates() {
  if (!ROLL_RAN) { readRolledDates_(); }
  return { first: ROLL_FIRST, last: ROLL_LAST };
}

/** The dates of the last recorded roll, from the script's status tab row. */
function readRolledDates_() {
  var ss = SpreadsheetApp.getActiveSpreadsheet();
  var settings = readSettings_(ss, []);
  if (!settings) { return; }
  var sheet = ss.getSheetByName(settings.statusTab);
  if (!sheet || sheet.getLastRow() < 1) { return; }
  var rows = sheet.getRange(1, 1, sheet.getLastRow(), DROPPED_LAST_COL)
                  .getValues();
  for (var i = 0; i < rows.length; i++) {
    if (String(rows[i][0]).trim() === SCRIPT_ROW) {
      var first = rows[i][DROPPED_FIRST_COL - 1];
      var last = rows[i][DROPPED_LAST_COL - 1];
      ROLL_FIRST = (first instanceof Date) ? first : null;
      ROLL_LAST = (last instanceof Date) ? last : null;
      return;
    }
  }
}

/** Remember a tab's dropped dates as part of this run's span. */
function noteDropped_(first, last) {
  ROLL_RAN = true;
  if (!ROLL_FIRST || first < ROLL_FIRST) { ROLL_FIRST = first; }
  if (!ROLL_LAST || last > ROLL_LAST) { ROLL_LAST = last; }
}

/** Write a row's dropped dates into the two columns kept for them. */
function writeDropped_(ss, settings, name, first, last) {
  var sheet = ss.getSheetByName(settings.statusTab);
  if (!sheet || sheet.getLastRow() < 1) { return; }
  var names = sheet.getRange(1, 1, sheet.getLastRow(), 1).getValues()
                   .map(function (r) { return String(r[0]).trim(); });
  var row = names.indexOf(name) + 1;
  if (row === 0) { return; }
  sheet.getRange(row, DROPPED_FIRST_COL).setValue(first);
  sheet.getRange(row, DROPPED_LAST_COL).setValue(last);
}

function rollDates() {
  return runRoll_(false);
}

function rollDatesFromMenu() {
  SpreadsheetApp.getUi().alert('Roll dates', runRoll_(false).join('\n'),
                               SpreadsheetApp.getUi().ButtonSet.OK);
}

function previewRollDates() {
  SpreadsheetApp.getUi().alert('Rolling would do this', runRoll_(true).join('\n'),
                               SpreadsheetApp.getUi().ButtonSet.OK);
}

/**
 * What this spreadsheet's Options tab comes to, so a sheet that is set up
 * wrongly says so here rather than behaving oddly on a trigger nobody is
 * watching. It also names the date each tab was last checked, which is what
 * decides whether rolling happens at all.
 */
function showSettings() {
  var ss = SpreadsheetApp.getActiveSpreadsheet();
  var report = [];
  var settings = readSettings_(ss, report);
  var lines;

  if (!settings) {
    lines = ['Script modified:   ' + MODIFIED, '',
             'Nothing would be rolled:', ''].concat(report);
  } else {
    lines = ['Script modified:   ' + MODIFIED,
             'Tabs to roll:      ' + settings.tabs.join(', '),
             'First date column: ' + columnLetters_(settings.firstDateCol)
               + ' (' + settings.firstDateCol + ')',
             'Email column:      ' + columnLetters_(settings.emailCol)
               + ' (' + settings.emailCol + ')',
             'Status tab:        ' + settings.statusTab,
             'Weeks kept:        ' + settings.ageWeeks
               + (readOptions_(ss).age_weeks ? '' : ' (no AGE_WEEKS row)'),
             'Last dropped:      ' + droppedSpan_(ss),
             ''];
    if (report.length) { lines = lines.concat(report, ['']); }

    //  The interlock, tab by tab: what the status tab says and how old it is.
    for (var i = 0; i < settings.tabs.length; i++) {
      var name = settings.tabs[i];
      var sheet = ss.getSheetByName(name);
      var sent = lastEmailSent_(ss, settings, name);
      var note;
      if (!sheet) {
        note = 'no such tab in this spreadsheet';
      } else if (!sent) {
        note = 'nothing in "' + settings.statusTab + '", so it will not roll'
               + ' until the emailer has sent for it';
      } else {
        var stale = dayDifference_(startOfDay_(new Date()), sent);
        note = 'last checked ' + formatDate_(ss, sent) + ', ' + stale
               + ' day(s) ago'
               + (stale > STALE_DAYS
                  ? ' - older than ' + STALE_DAYS + ', so it will not roll'
                  : '');
      }
      lines.push(name + ': ' + note);
    }
  }

  SpreadsheetApp.getUi().alert('Rolling settings', lines.join('\n'),
                               SpreadsheetApp.getUi().ButtonSet.OK);
}

/** The dates of the last recorded roll, as a line for the settings dialog. */
function droppedSpan_(ss) {
  var span = rolledDates();
  if (!span.first) { return 'nothing has been dropped yet'; }
  return (span.first.getTime() === span.last.getTime())
    ? formatDate_(ss, span.first)
    : formatDate_(ss, span.first) + ' to ' + formatDate_(ss, span.last);
}

/** A column number as the letters the Options tab would name it by. */
function columnLetters_(column) {
  var letters = '';
  while (column > 0) {
    var rest = (column - 1) % 26;
    letters = String.fromCharCode(65 + rest) + letters;
    column = (column - 1 - rest) / 26;
  }
  return letters;
}

function runRoll_(preview) {
  var ss = SpreadsheetApp.getActiveSpreadsheet();
  var report = [SCRIPT_ROW + ', modified ' + MODIFIED];
  var settings = readSettings_(ss, report);
  if (settings) {
    ensureStatusTab_(ss, settings, preview);
    for (var i = 0; i < settings.tabs.length; i++) {
      rollTab_(ss, settings.tabs[i], settings, preview, report);
    }
    //  A preview writes nothing, so only a real roll leaves its mark.
    if (!preview) { recordScript_(ss, settings); }
  }
  Logger.log(report.join('\n'));
  return report;
}

/**
 * Note in the status tab which copy of the script ran and when, in a row of
 * its own so it cannot be mistaken for one of the schedule tabs the emailer
 * keeps rows for.
 */
function recordScript_(ss, settings) {
  var sheet = ss.getSheetByName(settings.statusTab);
  if (!sheet) { return; }
  var note = 'rolled by this script, modified ' + MODIFIED;
  var names = sheet.getRange(1, 1, Math.max(sheet.getLastRow(), 1), 1)
                   .getValues().map(function (r) { return String(r[0]).trim(); });
  var row = names.indexOf(SCRIPT_ROW) + 1;
  if (row === 0) {
    sheet.appendRow([SCRIPT_ROW, new Date(), note]);
    row = sheet.getLastRow();
  } else {
    sheet.getRange(row, 2).setValue(new Date());
    sheet.getRange(row, 3).setValue(note);
  }
  //  The ends of this run, across every tab. A run that dropped nothing
  //  leaves whatever the last one that did dropped.
  if (ROLL_FIRST) {
    sheet.getRange(row, DROPPED_FIRST_COL).setValue(ROLL_FIRST);
    sheet.getRange(row, DROPPED_LAST_COL).setValue(ROLL_LAST);
  }
}

/**
 * The Options tab as a map from option name -- lower case, hyphens read as
 * underscores -- to the value in column B. Rows with no value are left out,
 * so a named but empty option reads as missing, as it does to the emailer.
 */
function readOptions_(ss) {
  var sheet = ss.getSheetByName(OPTIONS_TAB);
  if (!sheet || sheet.getLastRow() < 1) { return null; }
  var rows = sheet.getRange(1, 1, sheet.getLastRow(),
                            Math.max(sheet.getLastColumn(), 2)).getValues();
  var options = {};
  for (var i = 0; i < rows.length; i++) {
    var name = String(rows[i][0]).trim().toLowerCase().replace(/-/g, '_');
    if (!name || name === 'option') { continue; }
    var value = String(rows[i][1] === null || rows[i][1] === undefined
                       ? '' : rows[i][1]).trim();
    if (!value) { continue; }
    options[name] = value;
  }
  return options;
}

/** Everything this script needs from the Options tab, or null with a why. */
function readSettings_(ss, report) {
  var options = readOptions_(ss);
  if (!options) {
    report.push('no "' + OPTIONS_TAB + '" tab to read the settings from');
    return null;
  }

  if (!options.first_date_column) {
    if (options.first_job_column) {
      report.push('this schedule is Static, its jobs recurring weekly, so it'
                  + ' has no dates to roll');
    } else {
      report.push('the ' + OPTIONS_TAB + ' tab has no FIRST_DATE_COLUMN row');
    }
    return null;
  }
  var firstDateCol = columnNumber_(options.first_date_column);
  if (!firstDateCol) {
    report.push('FIRST_DATE_COLUMN is "' + options.first_date_column
                + '", which is not a column');
    return null;
  }

  //  Without the status tab there is no interlock, and rolling a schedule
  //  the emailer may have stopped mailing about is exactly what the
  //  interlock is there to prevent.
  if (!options.status_tab) {
    report.push('the ' + OPTIONS_TAB + ' tab has no STATUS_TAB row, so there'
                + ' is no record of the emailer running to roll against');
    return null;
  }

  var tabs = tabNames_(options, report);
  if (!tabs) { return null; }

  var emailCol = options.email_column ? columnNumber_(options.email_column) : 2;
  if (!emailCol) {
    report.push('EMAIL_COLUMN is "' + options.email_column
                + '", which is not a column');
    return null;
  }

  //  How many passed columns to keep. Left out, the sheet gets the default;
  //  given as anything but a whole number of one or more, nothing is rolled,
  //  since both reading it as the default and rounding it would throw away
  //  columns the sheet asked to keep.
  var ageWeeks = DEFAULT_AGE_WEEKS;
  if (options.age_weeks) {
    ageWeeks = Number(options.age_weeks);
    if (!(ageWeeks >= 1) || ageWeeks !== Math.floor(ageWeeks)) {
      report.push('AGE_WEEKS is "' + options.age_weeks + '", which is not a'
                  + ' whole number of weeks of one or more');
      return null;
    }
  }

  return {
    tabs: tabs,
    firstDateCol: firstDateCol,
    emailCol: emailCol,
    statusTab: options.status_tab,
    ageWeeks: ageWeeks
  };
}

/**
 * The tabs to roll: a schedule that watches one names it with a bare TAB
 * row, and one that watches several numbers them TAB-1, TAB-2 and so on.
 */
function tabNames_(options, report) {
  if (options.tab) {
    if (options.tab_1) {
      report.push('the ' + OPTIONS_TAB + ' tab has both a TAB row and a TAB-1'
                  + ' row; use one or the other');
      return null;
    }
    return [options.tab];
  }

  var names = [];
  for (var n = 1; options['tab_' + n]; n++) {
    names.push(options['tab_' + n]);
  }
  if (!names.length) {
    report.push('the ' + OPTIONS_TAB + ' tab names no tabs: it needs a TAB'
                + ' row, or TAB-1 and the rest');
    return null;
  }

  var wanted = Number(options.number_tabs);
  if (wanted && wanted !== names.length) {
    report.push('NUMBER_TABS says ' + wanted + ' but ' + names.length
                + ' TAB rows were found; rolling the ' + names.length
                + ' that are named');
  }
  return names;
}

/** A column named as a letter, as the Options tab names them, or a number. */
function columnNumber_(value) {
  var text = String(value).trim().toUpperCase();
  if (/^[0-9]+$/.test(text)) { return Number(text); }
  if (!/^[A-Z]+$/.test(text)) { return 0; }
  var column = 0;
  for (var i = 0; i < text.length; i++) {
    column = column * 26 + (text.charCodeAt(i) - 64);
  }
  return column;
}

/** The status tab, created with a row per schedule tab if it is missing. */
function ensureStatusTab_(ss, settings, preview) {
  var sheet = ss.getSheetByName(settings.statusTab);
  //  A preview must leave the spreadsheet exactly as it found it, so it
  //  neither makes the tab nor adds the rows and headings a roll would.
  if (preview) { return sheet; }
  if (!sheet) {
    sheet = ss.insertSheet(settings.statusTab);
    sheet.getRange(1, 1, 1, DROPPED_LAST_COL)
         .setValues([['Tab', 'Last email sent', 'Note', DROPPED_FIRST_HEAD,
                      DROPPED_LAST_HEAD]]);
    sheet.getRange(1, 1, 1, DROPPED_LAST_COL).setFontWeight('bold');
    sheet.setColumnWidth(1, 160);
    sheet.setColumnWidth(2, 160);
    sheet.setColumnWidth(3, 420);
    sheet.setColumnWidth(DROPPED_FIRST_COL, 140);
    sheet.setColumnWidth(DROPPED_LAST_COL, 140);
  } else if (String(sheet.getRange(1, 1).getValue()).trim() === 'Tab') {
    //  A status tab the emailer made has the three columns it writes and a
    //  heading row. Name the two columns this script adds, leaving any
    //  heading already there alone.
    var heads = sheet.getRange(1, DROPPED_FIRST_COL, 1, 2).getValues()[0];
    if (!String(heads[0]).trim() && !String(heads[1]).trim()) {
      sheet.getRange(1, DROPPED_FIRST_COL, 1, 2)
           .setValues([[DROPPED_FIRST_HEAD, DROPPED_LAST_HEAD]])
           .setFontWeight('bold');
      sheet.setColumnWidth(DROPPED_FIRST_COL, 140);
      sheet.setColumnWidth(DROPPED_LAST_COL, 140);
    }
  }
  var names = sheet.getRange(1, 1, Math.max(sheet.getLastRow(), 1), 1)
                   .getValues().map(function (r) { return String(r[0]).trim(); });
  for (var i = 0; i < settings.tabs.length; i++) {
    if (names.indexOf(settings.tabs[i]) === -1) {
      sheet.appendRow([settings.tabs[i], '', 'written by the emailer program']);
    }
  }
  return sheet;
}

/** The date in the status tab for one schedule tab, or null. */
function lastEmailSent_(ss, settings, tabName) {
  var sheet = ss.getSheetByName(settings.statusTab);
  if (!sheet || sheet.getLastRow() < 1) { return null; }
  var rows = sheet.getRange(1, 1, sheet.getLastRow(), 2).getValues();
  for (var i = 0; i < rows.length; i++) {
    if (String(rows[i][0]).trim() === tabName) {
      var value = rows[i][1];
      if (value instanceof Date) { return value; }
      if (value === '' || value === null) { return null; }
      var parsed = new Date(value);
      return isNaN(parsed.getTime()) ? null : parsed;
    }
  }
  return null;
}

function startOfDay_(date) {
  return new Date(date.getFullYear(), date.getMonth(), date.getDate());
}

function dayDifference_(later, earlier) {
  return Math.round((startOfDay_(later) - startOfDay_(earlier)) / 86400000);
}

function formatDate_(ss, date) {
  return Utilities.formatDate(date, ss.getSpreadsheetTimeZone(), 'M/d/yyyy');
}

function rollTab_(ss, tabName, settings, preview, report) {
  var sheet = ss.getSheetByName(tabName);
  if (!sheet) {
    report.push(tabName + ': no such tab');
    return;
  }

  var today = startOfDay_(new Date());
  var sent = lastEmailSent_(ss, settings, tabName);
  if (!sent) {
    report.push(tabName + ': no email recorded in "' + settings.statusTab
                + '" yet, so not rolling');
    return;
  }
  var stale = dayDifference_(today, sent);
  if (stale > STALE_DAYS) {
    report.push(tabName + ': last check was ' + formatDate_(ss, sent) + ', '
                + stale + ' days ago - the emailer looks stopped, so not rolling');
    return;
  }

  //  A date is rolled away once it is more than AGE_WEEKS weeks past, which
  //  with a column a week is the same as keeping that many passed columns.
  var cutoff = new Date(today.getFullYear(), today.getMonth(),
                        today.getDate() - settings.ageWeeks * 7);
  var dates = dateColumns_(sheet, settings);
  if (dates.length < 2) {
    report.push(tabName + ': fewer than two dates in row ' + DATE_ROW
                + ', so not rolling');
    return;
  }

  var rolled = 0;
  var firstDropped = null;
  var lastDropped = null;
  while (rolled < MAX_ROLLS && startOfDay_(dates[0]) < cutoff) {
    var step = dayDifference_(dates[dates.length - 1], dates[dates.length - 2]);
    if (step < 1) { step = 7; }
    var newDate = new Date(dates[dates.length - 1]);
    newDate.setDate(newDate.getDate() + step);
    var dropped = formatDate_(ss, dates[0]);

    if (preview) {
      report.push(tabName + ': would drop ' + dropped + ' and add '
                  + formatDate_(ss, newDate));
    } else {
      //  The dates after the oldest may be formulas counting from it. Fix
      //  the next one as a plain date first, or deleting the oldest column
      //  leaves it with nothing to count from.
      sheet.getRange(DATE_ROW, settings.firstDateCol + 1).setValue(dates[1]);
      sheet.deleteColumn(settings.firstDateCol);
      //  After the deletion:
      var lastCol = settings.firstDateCol + dates.length - 2;
      sheet.insertColumnAfter(lastCol);
      copyColumnLook_(sheet, lastCol, lastCol + 1);
      //  A formula counting from the date before it, like the others, so
      //  the whole row stays in step if the first date is ever changed.
      sheet.getRange(DATE_ROW, lastCol + 1)
           .setFormulaR1C1('=R[0]C[-1]+' + step);
      clearChecks_(sheet, settings, lastCol + 1);
      SpreadsheetApp.flush();
      report.push(tabName + ': dropped ' + dropped + ', added '
                  + formatDate_(ss, newDate));
      if (!firstDropped) { firstDropped = dates[0]; }
      lastDropped = dates[0];
    }

    dates.shift();
    dates.push(newDate);
    rolled++;
  }

  if (firstDropped) {
    noteDropped_(firstDropped, lastDropped);
    writeDropped_(ss, settings, tabName, firstDropped, lastDropped);
  }

  if (rolled === 0) {
    report.push(tabName + ': nothing to roll (oldest date is '
                + formatDate_(ss, dates[0]) + ')');
  }
}

/** Every date in the date row, left to right, stopping at the first gap. */
function dateColumns_(sheet, settings) {
  var width = sheet.getLastColumn();
  if (width < settings.firstDateCol) { return []; }
  var values = sheet.getRange(DATE_ROW, settings.firstDateCol, 1,
                              width - settings.firstDateCol + 1).getValues()[0];
  var dates = [];
  for (var i = 0; i < values.length; i++) {
    if (values[i] instanceof Date) {
      dates.push(values[i]);
    } else if (dates.length > 0) {
      break;   // past the end of the date block
    }
  }
  return dates;
}

/** Give the new column the look and the checkboxes of the one before it. */
function copyColumnLook_(sheet, fromCol, toCol) {
  var rows = Math.max(sheet.getMaxRows(), 1);
  var from = sheet.getRange(1, fromCol, rows, 1);
  var to = sheet.getRange(1, toCol, rows, 1);
  from.copyTo(to, SpreadsheetApp.CopyPasteType.PASTE_FORMAT, false);
  from.copyTo(to, SpreadsheetApp.CopyPasteType.PASTE_DATA_VALIDATION, false);
  sheet.setColumnWidth(toCol, sheet.getColumnWidth(fromCol));
}

/** Unchecked boxes for every person in the new column. */
function clearChecks_(sheet, settings, column) {
  var lastRow = lastPersonRow_(sheet, settings);
  if (lastRow < FIRST_PERSON_ROW) { return; }
  var count = lastRow - FIRST_PERSON_ROW + 1;
  var values = [];
  for (var i = 0; i < count; i++) { values.push([false]); }
  sheet.getRange(FIRST_PERSON_ROW, column, count, 1).setValues(values);
}

/** The last row holding a person, found from the email column. */
function lastPersonRow_(sheet, settings) {
  var lastRow = sheet.getLastRow();
  if (lastRow < FIRST_PERSON_ROW) { return FIRST_PERSON_ROW - 1; }
  var emails = sheet.getRange(FIRST_PERSON_ROW, settings.emailCol,
                              lastRow - FIRST_PERSON_ROW + 1, 1).getValues();
  var found = FIRST_PERSON_ROW - 1;
  for (var i = 0; i < emails.length; i++) {
    if (String(emails[i][0]).indexOf('@') > 0) {
      found = FIRST_PERSON_ROW + i;
    }
  }
  return found;
}
