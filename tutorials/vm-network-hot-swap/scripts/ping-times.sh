pkill -x ping
for f in a b; do
  n=$(grep -c "bytes from" /tmp/ping-$f.log)
  if [ "$n" = 0 ]; then echo "peer-$f: no replies"; continue; fi
  first=$(grep -m1 "bytes from" /tmp/ping-$f.log | cut -d" " -f1 | tr -d "[]")
  last=$(grep "bytes from" /tmp/ping-$f.log | tail -n 1 | cut -d" " -f1 | tr -d "[]")
  echo "peer-$f: replies=$n first=$(date -u -d @${first%.*} +%T) last=$(date -u -d @${last%.*} +%T)"
done
