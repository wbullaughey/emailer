# sheet URL
# name column
# email column
# first date column,
# days before
# return address. Columns can be letters or numbers. It checks the sheet every 10 minutes and runs until killed.

nohup bin/emailer "https://docs.google.com/spreadsheets/d/1eUWrcUAwlzMOYCDz0Loa6rLaMkmAbhTJMFunF7C2-h4/edit?gid=0#gid=0" A B D 3 wayne-bu@gmail.com message.txt --once --dry-run  &> list.txt
