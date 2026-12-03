import { SQSClient, SendMessageCommand } from "@aws-sdk/client-sqs";
import { randomUUID } from "node:crypto";
import type { APIGatewayProxyEventV2, APIGatewayProxyResultV2 } from "aws-lambda";

const sqs = new SQSClient({});
const QUEUE_URL = process.env.QUEUE_URL!;
const EMAIL_RE = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

function reply(statusCode: number, body: unknown, correlationId?: string): APIGatewayProxyResultV2 {
  return {
    statusCode,
    headers: { "content-type": "application/json", ...(correlationId ? { "x-correlation-id": correlationId } : {}) },
    body: JSON.stringify(body),
  };
}

export function validate(raw: unknown): { errors: string[]; value?: { eventId: string; seats: number; email: string } } {
  const errors: string[] = [];
  const b = (raw ?? {}) as Record<string, unknown>;
  if (typeof b.eventId !== "string" || b.eventId.trim() === "") errors.push("eventId requis");
  if (!Number.isInteger(b.seats) || (b.seats as number) < 1 || (b.seats as number) > 6) errors.push("seats : entier de 1 à 6");
  if (typeof b.email !== "string" || !EMAIL_RE.test(b.email)) errors.push("email invalide");
  if (errors.length) return { errors };
  return { errors, value: { eventId: b.eventId as string, seats: b.seats as number, email: b.email as string } };
}

export const handler = async (event: APIGatewayProxyEventV2): Promise<APIGatewayProxyResultV2> => {
  const correlationId = event.headers?.["x-correlation-id"] ?? randomUUID();

  const idempotencyKey = event.headers?.["idempotency-key"];
  if (!idempotencyKey) return reply(400, { error: "en-tête Idempotency-Key requis" }, correlationId);

  let parsed: unknown;
  try {
    const text = event.isBase64Encoded ? Buffer.from(event.body ?? "", "base64").toString("utf8") : event.body ?? "";
    parsed = JSON.parse(text);
  } catch {
    return reply(400, { error: "corps JSON invalide" }, correlationId);
  }
  const { errors, value } = validate(parsed);
  if (!value) return reply(400, { errors }, correlationId);

  const orderId = randomUUID();
  const message = { orderId, correlationId, idempotencyKey, ...value, createdAt: new Date().toISOString() };
  await sqs.send(new SendMessageCommand({ QueueUrl: QUEUE_URL, MessageBody: JSON.stringify(message) }));

  console.log(JSON.stringify({ level: "info", msg: "commande acceptée", correlationId, orderId }));
  return reply(202, { orderId, correlationId }, correlationId);
};
