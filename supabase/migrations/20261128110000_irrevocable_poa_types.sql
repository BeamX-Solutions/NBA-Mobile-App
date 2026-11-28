-- The Irrevocable Power of Attorney becomes a Scale 4A document, alone and
-- combined with the deed it accompanies.
--
-- Decided by the client's barrister on 28 November 2026. Some States prepare
-- an Irrevocable Power of Attorney as an instrument of transfer, so it is
-- charged like one: Scale 4A, on the consideration. Some prepare it together
-- with the deed, as one document carrying one fee:
--
--   Deed of Assignment/Irrevocable Power of Attorney
--   Deed of Transfer/Irrevocable Power of Attorney
--   Deed of Conveyance/Irrevocable Power of Attorney
--
-- Each stands beside the plain deed; a practitioner picks whichever they are
-- preparing. The existing power_of_attorney value becomes the ordinary Power
-- of Attorney, still outside the scale (paragraph 2 of the Order), which the
-- clients relabel. No invoice was ever drawn on it, since create_transaction
-- refuses a document without a scale fee.
--
-- ADD VALUE is alone in this file because a new enum value cannot be used in
-- the transaction that adds it. Pricing, codes and labels follow in
-- 20261128110100_irrevocable_poa_fee.sql.

alter type public.document_type add value if not exists 'irrevocable_power_of_attorney' before 'power_of_attorney';
alter type public.document_type add value if not exists 'deed_of_assignment_ipoa' after 'deed_of_assignment';
alter type public.document_type add value if not exists 'deed_of_transfer_ipoa' after 'deed_of_transfer';
alter type public.document_type add value if not exists 'deed_of_conveyance_ipoa' after 'deed_of_conveyance';
