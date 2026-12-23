# Connect CROW to a TAK Server

CROW is the free, open-source TAK server by C4 Raven.
Link your CROW server to a TAK Server so devices on both sides see each other:
positions, markers and chat. Their TAK Server must run TAK Federation
Hub. CROW links to their hub, and their hub passes the data on to their
TAK Server.

Some labels in the web console still say **Raven**. They mean CROW.

The full reference is
[Connecting CROW servers with Federation Hub](federation.md).

## Before you start

- **Federation Hub is running on your CROW server.** The **Federation Hub**
  page shows the hub as **Reachable**. Not installed? See
  [Federation Hub in the install details](install-details.md#federation-hub).
- **You know which users to share.** Only users routed to the partner
  share (CROW 2.5.27 and later). You route them after connecting, in
  step 3 of [Check it works](#check-it-works).
- **Their TAK Server runs TAK Federation Hub.** Ask their admin. CROW
  does not link to a TAK Server without one.
- **You agree who connects.** One side connects, the other waits. Never
  both. Pick the side that can get through the other's firewall.

## Step by step

### You, in CROW

1. Open **Federation Hub** and click **Connect a server**.
2. **Server type:** choose **TAK Server**. Click **Next**.

   ![Server type: TAK Server](images/federation/connect-type-tak.jpg)

3. **Swap certificates:** click **Download instructions for the other
   admin** and send the zip to the TAK admin. It holds the steps and our CA file.

   ![Swap certificates](images/federation/connect-certs.jpg)

4. Under **Their CA certificate**, upload the CA file they send you: the
   CA of their Federation Hub. Type a **Partner name**, for example
   "County TAK". Click **Next**.
5. **Who connects:** choose what you agreed.
   - **They connect to us:** give them the address CROW shows, exactly
     as shown.
   - **We connect to them:** type their hub's address. Leave **Port** at
     9102. Click **Test reachability**. Both lines should be green.

   ![Who connects](images/federation/connect-who-connects.jpg)

6. **What to share:** leave **What we accept from them** on
   **Everything**. Click **Next**.
7. **Review & connect:** click **Download instructions for the other
   admin** again and send this file. It now matches who connects. Click
   **Connect**.

   ![Review & connect](images/federation/connect-review.jpg)

CROW now waits for the other side. That is normal. Click **Done**.

### The TAK admin, in their Federation Hub

The instructions file lists these steps for them:

1. Open the Federation Hub admin console.
2. Add your CA file as a trusted CA.
3. Send you their hub's CA file.
4. The connection:
   - If **they** connect: add an outgoing connection to your address,
     protocol v2, TLS on.
   - If **you** connect: add nothing, and keep port 9102 open to you.
5. In their hub's policy, link your CA and their TAK Server both ways,
   sharing all groups.
6. **Save AND activate** the policy. Saving alone does nothing.

![A Federation Hub policy with rules both ways](images/federation/native-policy-editor.jpg)

Nothing changes on their TAK Server itself.

## Check it works

1. In CROW, open **Federation Hub**. The partner card should say
   **Connected**. **Waiting** means the other side has not finished yet.

   ![Partner cards](images/federation/partners.jpg)

2. Click **Check connection** on the card. Every line should pass. A red
   line says what to fix.
3. Open the **Users routing** tab, tick the users to share and click
   **Add selected** on the partner's card, then confirm **Start sharing**.
4. Drop a marker on a routed user's device and send it. Ask the other
   admin if it shows up, and have them send one back.

## Problems

| What you see | Fix |
|--------------|-----|
| **Connected**, but no data. | Their hub policy needs rules both ways to their TAK Server, then **Save AND activate**. Check your users are routed to the partner on **Users routing**. |
| The link comes up and drops again and again. | Both sides connect. Keep one: on the card click **Stop connecting to them**, or they remove their outgoing connection. |
| The card stays on **Waiting**. | They have not finished. Send the instructions again: **More actions** > **Instructions for the other admin**. |
| **Test reachability** fails. | Use port 9102 and their exact address. Ask them to open the port in their firewall. |
| "This is not a certificate authority". | You uploaded a server certificate. Ask for their hub's CA file. |
| You picked the wrong server type. | **More actions** > **Remove**, then **Connect a server** again. |

More fixes are in [Troubleshooting](federation.md#troubleshooting).
