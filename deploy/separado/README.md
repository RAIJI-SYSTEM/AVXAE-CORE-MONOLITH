# Serviços em "máquinas" separadas (prova local)

Simula na sua máquina o deploy com cada serviço numa máquina própria.
Cada arquivo é um projeto compose isolado, com **rede e banco próprios**.
As "máquinas" só se enxergam por `IP:porta` (aqui, o IP do Docker no host,
`172.17.0.1`, no lugar dos IPs privados da AWS):

| "Máquina"      | Arquivo         | Endereço "privado"   | Tem dentro                  |
|----------------|-----------------|----------------------|-----------------------------|
| rabbitmq       | `rabbitmq.yml`  | `172.17.0.1:5672`    | RabbitMQ                    |
| keycloak       | `keycloak.yml`  | `172.17.0.1:8180`    | Keycloak + Postgres próprio |
| s3             | `s3.yml`        | `172.17.0.1:9010`    | RustFS (no lugar do S3)     |
| monolito       | `monolito.yml`  | `172.17.0.1:8081`    | monolito + Postgres próprio |
| chat           | `chat.yml`      | `172.17.0.1:3001`    | chat + Mongo próprio        |
| kong (borda)   | `kong.yml`      | `localhost:8000`     | Kong (única entrada)        |

Na AWS, cada arquivo vira uma máquina e `HOST_IP` vira o IP privado de cada uma.

```bash
./separado.sh up        # sobe todas as "máquinas"
./separado.sh down      # para todas (os dados ficam)
./separado.sh status    # o que está rodando
./separado.sh stop chat # derruba uma "máquina" (ex.: para testar falhas)
./separado.sh start chat
./separado.sh destroy   # apaga containers e volumes da simulação
```

## Demonstração de falhas

Com tudo no ar (`./separado.sh up`), rode `./testar-falhas.sh`. Ele derruba e religa
cada "máquina" e mostra o que continua funcionando:

| Derrubado   | Continua funcionando                                                              |
|-------------|-----------------------------------------------------------------------------------|
| monolito    | login, chat (enviar e listar). O push das mensagens fica guardado na fila e é entregue quando o monolito volta |
| chat        | todo o monolito (caronas, busca, cancelamento). Os avisos de carona para o chat ficam na fila e são processados quando o chat volta |
| keycloak    | quem já está logado continua usando monolito e chat (o Kong confere o token sozinho); só login novo falha |
| kong        | nada: é a única entrada (ponto único aceito)                                       |
