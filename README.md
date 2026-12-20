# queue_sqs

The jobs of BinX's [queue](https://github.com/binx-packages/queue) package, kept in [Amazon SQS](https://aws.amazon.com/sqs/), written in BinX.

```sh
binx add github.com/binx-packages/queue
binx add github.com/binx-packages/queue-sqs
```

```
import queue
import queue_sqs

fn send_receipt(j: queue.Job) -> ! {
  print("receipt for order {j.payload}")
}

fn main() -> ! {
  let s = queue_sqs.on_sqs()?

  queue.push(s, queue.job("send_receipt", "1043").on_queue("emails"))?

  queue.worker(s)
    .handle("send_receipt", send_receipt)
    .serve("emails", 4)
    .run()
}
```

SQS is AWS's managed queue: nothing to run or back up, and it grows with you. Your job code is the same as on any other store; changing from PostgreSQL to SQS is changing the line that makes the store.

## Contents

- [Making the store](#making-the-store)
- [What works, and what SQS can't do](#what-works-and-what-sqs-cant-do)
- [How it keeps jobs](#how-it-keeps-jobs)
- [Permissions](#permissions)
- [Compared with Laravel's SQS queue](#compared-with-laravels-sqs-queue)
- [Tests](#tests)
- [License](#license)

## Making the store

| | |
|---|---|
| `queue_sqs.on_sqs()?` | The store, with the region and keys found as the AWS SDKs find them: `AWS_REGION`, `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`, a profile, SSO, or the role of the machine or container it runs on (see the [aws](https://github.com/binx-packages/aws) package). `AWS_ENDPOINT_URL` points it at an emulator such as ElasticMQ or LocalStack. |
| `queue_sqs.store(client)` | The store on an [sqs](https://github.com/binx-packages/sqs) client you made: another region, time limits, a session of your own. |
| `queue_sqs.store_with(client, prefix)` | The same, with a prefix in front of every queue's name: several apps in one account, or tests. |

A queue is the SQS queue of the same name, made (with SQS's defaults) the first time it's used, so `emails` with the prefix `shop-` is the SQS queue `shop-emails`. Make them yourself beforehand (Terraform, CloudFormation) if you'd rather the app couldn't: the store only looks them up then. SQS names have letters, digits, `-` and `_`, up to 80 characters with the `-dead` of the dead jobs' queue; another name fails when the job is pushed, with Invalid.

Workers in the program that pushed a job are woken at once; workers in other programs see it on their timer (`poll_every`, every second by default).

## What works, and what SQS can't do

SQS keeps messages, not a table of jobs: it can't look one up by the queue's id, or list them. So this store passes [`queue.check_broker`](https://github.com/binx-packages/queue#stores-on-a-message-broker), the checks for stores on a message broker, rather than `check_store`.

**Works as on any store:** pushing (one job or many), delays and `at` times (also past SQS's own 15 minutes), time limits, retries with backoff (the attempt count, errors and meta carried along), jobs that fail for good, `touch` (a worker that needs more time), `queue.counts` (from SQS's own counters), `queue.clear`, and everything built on these: chains, workflows, schedules and the dashboard's counts.

**Not kept:** priorities (SQS has none: jobs come roughly in the order they were sent) and progress messages.

**Needs a coordinator** (`store.with_coord(...)`, borrowing a Redis or PostgreSQL store's `coord`): unique jobs, rate limits, batches and running on one server only, which need a shared place for locks and counters that SQS doesn't have.

**Answers Unavailable:** `queue.find`, `queue.list`, and retrying, cancelling or deleting one job by id (`queue.retry`, `queue.cancel`, `queue.delete`). Dead jobs wait in the queue `<queue>-dead`, where `queue.counts` counts them, `queue.clear(s, name, "dead")` empties it, and the AWS console or SQS's "start DLQ redrive" (`sqs.move_messages` in the sqs package) can send them back.

## How it keeps jobs

| The queue | In SQS |
|---|---|
| A queue | The SQS queue `<prefix><queue>` (a standard queue) |
| A job | A message whose body is JSON: the job's kind, payload, options and meta, its own id (SQS's message id changes when a job is sent again, the queue's doesn't), and the attempts before this message |
| Delay, or a time to run at | The message's delay, up to 15 minutes. A longer wait is written in the body, and the message sent again with SQS's longest delay until the time comes |
| A job's time limit | How long SQS hides the message from other workers: the limit plus one second, so a worker stopped at the limit says so first |
| Taking a job | `ReceiveMessage` without waiting, up to 10 at a time; the attempt is the body's count plus SQS's `ApproximateReceiveCount` |
| Done | The message is deleted |
| Tried again later | Sent again with the new count, errors and delay; then the old one is deleted |
| Failed for good | Sent to `<queue>-dead` with its last error; the old one is deleted |
| A worker that stopped | SQS shows the message again once its time is over; past its tries, it goes to the dead queue |
| A body that isn't a job | Moved to the dead queue as it is |
| `queue.clear` | SQS's `PurgeQueue`, as Laravel does: it takes jobs workers hold too, and SQS allows it once a minute per queue (sooner fails with Conflict) |

Finished jobs aren't kept (`prune` has nothing to do), and stuck jobs need no rescuing: SQS shows them again by itself.

SQS gives each message at least once. If a worker takes longer than its time limit, or a delete is lost, a job can run twice: as on every queue, a job should be safe to run again (or be unique through a coordinator).

## Permissions

The IAM actions the store uses, on `arn:aws:sqs:<region>:<account>:<prefix>*`: `sqs:GetQueueUrl`, `sqs:SendMessage`, `sqs:ReceiveMessage`, `sqs:DeleteMessage`, `sqs:ChangeMessageVisibility`, `sqs:GetQueueAttributes` and `sqs:ListQueues` (counts), `sqs:PurgeQueue` (clear), and `sqs:CreateQueue` unless you make the queues yourself.

## Compared with Laravel's SQS queue

| | Laravel (`sqs` driver) | queue_sqs |
|---|---|---|
| Delays | Up to 15 minutes | Any length |
| Retries | `tries`, `backoff` (by changing the message's visibility) | `tries`, backoff, attempt count and errors kept across retries |
| Failed jobs | The `failed_jobs` table in your database | The queue `<queue>-dead`, with the last error |
| A worker that crashes | The message comes back after the visibility timeout | The same, after the job's own time limit, and counted as a try |
| Queues | Must exist | Made on first use, or looked up |
| Unique jobs, rate limits, batches | Need the cache and the database | Need a coordinator (`store.with_coord(...)`) |
| `queue:clear` | `PurgeQueue` | `PurgeQueue` |
| Workers woken on a push | No: they poll | Yes in the same program; others poll |

In Go and Rust, SQS is used through AWS's SDKs (aws-sdk-go-v2, the aws-sdk-sqs crate) with a loop you write: retries, dead jobs, long delays and the worker pool are yours. Ruby's Shoryuken is the closest to this store.

## Tests

```sh
./test.sh          # starts ElasticMQ 1.7.1 in Docker, runs the tests with 100% coverage
./test.sh --all    # ElasticMQ 1.6.16 and 1.7.1
```

Amazon SQS itself can't run on a laptop, so the tests use [ElasticMQ](https://github.com/softwaremill/elasticmq), an implementation of SQS's API. They run `queue.check_broker` against it, two stores sharing a queue (every job runs once), touching, a long wait, a job shown again past its tries, odd messages, a queue deleted under a worker, and a server that's down.

## License

[Apache License 2.0](LICENSE).
