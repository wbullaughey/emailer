/**
 * Rolls the date columns of each schedule tab: once a date is more than a
 * month past, its column is deleted and a new date is added at the far end,
 * so each tab keeps the same number of dates.
 *
 * Safety interlock: the emailer program writes the date it last checked each
 * schedule tab into the status tab, one row per tab, every day it runs. If
 * that date is more than STALE_DAYS old, this script leaves the tab alone --
 * otherwise a stopped emailer would let the schedule roll away from under it. When the emailer
 * runs again and sends, the script rolls as many times as needed to catch up.
 *
 * Install: Extensions > Apps Script, paste this in, Save. Run "rollDates"
 * once to authorise it, then add a weekly trigger (Triggers > Add trigger >
 * rollDates > Time-driven > Week timer).
 */

var SCHEDULE_TABS   = ['Camera', 'In House Sound', 'Streaming Sound'];
var STATUS_TAB      = 'Emailer Status';
var DATE_ROW        = 1;   // row holding the dates
var FIRST_PERSON_ROW = 3;  // first row holding a person
var FIRST_DATE_COL  = 6;   // column F (E holds Consent, D Notification Preference)
var EMAIL_COL       = 2;   // column B, used to find the last person row
var STALE_DAYS      = 7;   // stop rolling if no email for this long
var AGE_MONTHS      = 1;   // roll a date away this long after it passed
var MAX_ROLLS       = 12;  // most columns to roll in one run

function onOpen() {
  SpreadsheetApp.getUi()
    .createMenu('Schedule')
    .addItem('Roll dates now', 'rollDatesFromMenu')
    .addItem('Show what rolling would do', 'previewRollDates')
    .addToUi();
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

function runRoll_(preview) {
  var ss = SpreadsheetApp.getActiveSpreadsheet();
  var report = [];
  ensureStatusTab_(ss);
  for (var i = 0; i < SCHEDULE_TABS.length; i++) {
    rollTab_(ss, SCHEDULE_TABS[i], preview, report);
  }
  Logger.log(report.join('\n'));
  return report;
}

/** The status tab, created with a row per schedule tab if it is missing. */
function ensureStatusTab_(ss) {
  var sheet = ss.getSheetByName(STATUS_TAB);
  if (!sheet) {
    sheet = ss.insertSheet(STATUS_TAB);
    sheet.getRange(1, 1, 1, 3).setValues([['Tab', 'Last email sent', 'Note']]);
    sheet.getRange(1, 1, 1, 3).setFontWeight('bold');
    sheet.setColumnWidth(1, 160);
    sheet.setColumnWidth(2, 160);
    sheet.setColumnWidth(3, 420);
  }
  var names = sheet.getRange(1, 1, Math.max(sheet.getLastRow(), 1), 1)
                   .getValues().map(function (r) { return String(r[0]).trim(); });
  for (var i = 0; i < SCHEDULE_TABS.length; i++) {
    if (names.indexOf(SCHEDULE_TABS[i]) === -1) {
      sheet.appendRow([SCHEDULE_TABS[i], '', 'written by the emailer program']);
    }
  }
  return sheet;
}

/** The date in the status tab for one schedule tab, or null. */
function lastEmailSent_(ss, tabName) {
  var sheet = ss.getSheetByName(STATUS_TAB);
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

function rollTab_(ss, tabName, preview, report) {
  var sheet = ss.getSheetByName(tabName);
  if (!sheet) {
    report.push(tabName + ': no such tab');
    return;
  }

  var today = startOfDay_(new Date());
  var sent = lastEmailSent_(ss, tabName);
  if (!sent) {
    report.push(tabName + ': no email recorded in "' + STATUS_TAB
                + '" yet, so not rolling');
    return;
  }
  var stale = dayDifference_(today, sent);
  if (stale > STALE_DAYS) {
    report.push(tabName + ': last check was ' + formatDate_(ss, sent) + ', '
                + stale + ' days ago - the emailer looks stopped, so not rolling');
    return;
  }

  var cutoff = new Date(today.getFullYear(), today.getMonth() - AGE_MONTHS,
                        today.getDate());
  var dates = dateColumns_(sheet);
  if (dates.length < 2) {
    report.push(tabName + ': fewer than two dates in row ' + DATE_ROW
                + ', so not rolling');
    return;
  }

  var rolled = 0;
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
      sheet.getRange(DATE_ROW, FIRST_DATE_COL + 1).setValue(dates[1]);
      sheet.deleteColumn(FIRST_DATE_COL);
      var lastCol = FIRST_DATE_COL + dates.length - 2;  // after the deletion
      sheet.insertColumnAfter(lastCol);
      copyColumnLook_(sheet, lastCol, lastCol + 1);
      //  A formula counting from the date before it, like the others, so
      //  the whole row stays in step if the first date is ever changed.
      sheet.getRange(DATE_ROW, lastCol + 1)
           .setFormulaR1C1('=R[0]C[-1]+' + step);
      clearChecks_(sheet, lastCol + 1);
      SpreadsheetApp.flush();
      report.push(tabName + ': dropped ' + dropped + ', added '
                  + formatDate_(ss, newDate));
    }

    dates.shift();
    dates.push(newDate);
    rolled++;
  }

  if (rolled === 0) {
    report.push(tabName + ': nothing to roll (oldest date is '
                + formatDate_(ss, dates[0]) + ')');
  }
}

/** Every date in the date row, left to right, stopping at the first gap. */
function dateColumns_(sheet) {
  var width = sheet.getLastColumn();
  if (width < FIRST_DATE_COL) { return []; }
  var values = sheet.getRange(DATE_ROW, FIRST_DATE_COL, 1,
                              width - FIRST_DATE_COL + 1).getValues()[0];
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
function clearChecks_(sheet, column) {
  var lastRow = lastPersonRow_(sheet);
  if (lastRow < FIRST_PERSON_ROW) { return; }
  var count = lastRow - FIRST_PERSON_ROW + 1;
  var values = [];
  for (var i = 0; i < count; i++) { values.push([false]); }
  sheet.getRange(FIRST_PERSON_ROW, column, count, 1).setValues(values);
}

/** The last row holding a person, found from the email column. */
function lastPersonRow_(sheet) {
  var lastRow = sheet.getLastRow();
  if (lastRow < FIRST_PERSON_ROW) { return FIRST_PERSON_ROW - 1; }
  var emails = sheet.getRange(FIRST_PERSON_ROW, EMAIL_COL,
                              lastRow - FIRST_PERSON_ROW + 1, 1).getValues();
  var found = FIRST_PERSON_ROW - 1;
  for (var i = 0; i < emails.length; i++) {
    if (String(emails[i][0]).indexOf('@') > 0) {
      found = FIRST_PERSON_ROW + i;
    }
  }
  return found;
}
