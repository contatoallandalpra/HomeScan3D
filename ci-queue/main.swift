var q = LatestQueue<Int, Int>()
for i in 0..<30 { q.push(i, 0, isNew: false) }
var seen = Set<Int>()
// todos são atualizados a cada quadro e só 6 são atendidos: ninguém pode ficar para trás
for f in 1...5 { for _ in 0..<6 { seen.insert(q.pop()!.id) }; for i in 0..<30 { q.push(i, f, isNew: false) } }
precondition(seen.count == 30, "fila com espera infinita")
q.push(99, 7, isNew: true); precondition(q.pop()!.id == 99, "novo sem prioridade")
q.push(50, 1, isNew: true); q.push(50, 2, isNew: true); precondition(q.pop()!.item == 2, "versao velha")
q.push(51, 1, isNew: true); q.remove(51); while let n = q.pop() { precondition(n.id != 51) }
precondition(q.isEmpty)
print("::notice::fila ok")
