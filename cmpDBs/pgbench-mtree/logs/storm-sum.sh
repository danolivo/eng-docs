d=$(ls -1d /var/lib/pgbm/ace/scenario/*diff-storm | tail -1)
awk -F, 'NR>1 { n++; rc[$4]++; if ($8==1) f++; if ($6>0) r++; s+=$5; t[$3]++; ts[$3]+=$5; if ($9>0) sk++ }
END { printf "diffs %d avg %.2f s, with rows %d, full %d, slot-skipped %d; rc:", n, s/n, r, f, sk; for (c in rc) printf " %s=%d", c, rc[c]; print ""
      for (x in t) printf "  %-18s %3d avg %.2f s\n", x, t[x], ts[x]/t[x] }' $d/storm.csv
ls $d | grep -v storm.csv | head
