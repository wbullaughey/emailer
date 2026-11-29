# sheet URL
# name column
# email column
# first date column,
# days before
# return address. Columns can be letters or numbers. It checks the sheet every 10 minutes and runs until killed.

nohup bin/emailer "https://docs.google.com/spreadsheets/d/1kzXlT0D0vcUmebO8fct5eLfdjZAjTBWPFw_trtU0-pU/edit?gid=0#gid=0" \
   A B D 3 wayne-bu@ucwc-pa.org --once \
   --tab=Camera --tab="In House Sound" --tab="Streaming Sound"
