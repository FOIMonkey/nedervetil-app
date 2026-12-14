require 'spec_helper'

RSpec.describe RequestJourney::Checks do
  def review(text, subject: 'Parks', recipient: 'Example Council',
             signer: 'Rowan Example', whole: false)
    body = whole ? text : RequestLetter.join(text, recipient, signer)
    described_class.review(subject: subject, body: body, recipient: recipient,
                           signer: signer)
  end

  it 'recognises unfinished fields without treating every bracket as a gap' do
    ['[Your full name]', '[START DATE]', '[insert topic here]',
     '{{council name}}', '<insert date range>'].each do |slot|
      expect(review("Please send the register for #{slot}.").line).
        to eq('Fill in the gaps')
    end
    expect(review('Please send the policy.', subject: '[Insert subject]').
      line).to eq('Fill in the gaps')
    expect(review('Please send reference [2025] [AB/34] with [redacted] ' \
                  'names and the columns [date] and [cost].')).to be_nil
  end

  it 'spots drafting instructions and replies, including smart punctuation' do
    ['Please draft a Freedom of Information request about the pool.',
     'Write me a polite FOI request for the parks budget.',
     'I need you to turn this into a concise FOIA request.',
     'You can copy and paste this into your email:',
     'Certainly! Here’s a draft FOI request you can use:',
     "Please send the plan.\r\nLet me know if you'd like me to rewrite it.",
     'Would you like me to tailor this request?'].each do |text|
      expect(review(text).line).to eq('Remove drafting instructions')
    end
  end

  it 'leaves the topic, register, punctuation and formatting alone' do
    ['Please send your ChatGPT policy and AI guidance.',
     'Please send the guide “How to write a FOI request”.',
     'AI helped translate this. Please send the list in CSV.',
     'Please let me know if you need clarification.',
     'You can copy and paste this into the spreadsheet.',
     'Under the Freedom of Information Act 2000, please send the accounts.',
     "1. Funding?\n2. Staffing?\n3. Repairs?\n4. Rent?\n5. Sales?\n6. Fees?",
     'Please send the report — including tables and appendices.'].each do |text|
      expect(review(text)).to be_nil
    end
  end

  it 'flags unresolved citations, leaving ordinary footnotes alone' do
    ["\uE200cite\uE202turn0search2\uE201",
     ':contentReference[oaicite:0]{index=0}'].each do |marker|
      expect(review("Please send that report #{marker}.").line).
        to eq('Check your references')
    end
    expect(review('Please send the report cited in footnote [1].')).to be_nil
  end

  it 'checks for a second letter only inside the fixed template' do
    text = "Dear FOI team,\nPlease send the charges.\nYours sincerely,\nRowan"
    expect(review(text).line).to eq('Check the greeting and sign-off')
    expect(review(text, whole: true)).to be_nil
    expect(review('Please send the charges.',
                  recipient: 'All Emails Office',
                  signer: 'My Case')).to be_nil
  end

  it 'recognises broad catch-alls and keeps specific signals ahead of length' do
    ['Please send all internal and external communications.',
     'Please send all e‑mails and WhatsApps about parking.',
     'Please send every Teams chat about bus routes.',
     'Please give a count of complaints and send all emails for each.',
     'Any and all documents concerning repairs.',
     'All records, including but not limited to notes.'].each do |text|
      expect(review(text).line).to eq('Name the records')
    end
    expect(review('Please include a list.', subject: 'All correspondence').
      line).to eq('Name the records')
    expect(review("Please send all emails.\n#{'abc' * 700}").line).
      to eq('Name the records')
    expect(review('All correspondence about [insert project].').line).
      to eq('Fill in the gaps')
  end

  it 'keeps scope advice neutral when the writer has supplied dates' do
    ['Please send all emails between the leader and the developer ' \
     'between 1 March 2025 and 31 March 2025.',
     'Please send all minutes of the Audit Committee from January 2025 ' \
     'to June 2025.'].each do |text|
      expect(review(text).note).
        to eq('Limit it to the people, dates and records you need.')
    end
  end

  it 'does not warn about a statistic, exclusion or particular meeting' do
    ['How many emails did you receive last year?',
     'What percentage of all emails were answered in 2025?',
     'What fraction of all messages were answered?',
     'All emails should be sent to me as plain text.',
     'Please do not send all emails. I only need the signed contract.',
     'I do not need all correspondence. Please send the decision.',
     'Please provide the report titled “All communications strategy”.',
     'Please give the annual cost of all communications staff.',
     'Please send the CCTV policy for your schools.',
     'Please send all emails from Parks to Finance on 4 May 2025.',
     'Copies of the minutes of the parks meeting on 16 May 2025.',
     'Send the retention policy for all emails.'].each do |text|
      expect(review(text)).to be_nil
    end
    expect(review('emails are stored for how long?', subject: 'All')).to be_nil
  end

  it 'prioritises explicit personal records over broad correspondence' do
    expect(review('Please send all emails you hold about me.').line).
      to eq('About you?')
    expect(review('Please send my medical records and all emails.').link.last).
      to eq(described_class::SUBJECT_ACCESS)
    expect(review('Please send CCTV footage of me in the foyer.').line).
      to eq('About you?')
    expect(review('My child goes to school. Please send the bus policy.')).
      to be_nil
    expect(review('Please send the policy for my home town.')).to be_nil
    expect(review('My records show a delay. Please send the timetable.')).
      to be_nil
    expect(review('Please remove my personal data from the report.')).to be_nil
    expect(review('Please send the leaflet titled “My personal data”.')).
      to be_nil
    expect(review('Please release the leaflet ‘My personal information’.')).
      to be_nil
    expect(review('Please send a copy of my personnel file.').line).
      to eq('About you?')
  end

  it 'recognises direct requests for the writer’s records or files' do
    ['Please send me my records.',
     'I would like a copy of my file.',
     'Please provide my own records.',
     'I need access to my files.'].each do |text|
      expect(review(text).line).to eq('About you?')
    end
  end

  it 'ignores references to records the writer already has' do
    ['Please acknowledge this request for our records.',
     'According to my records the contract was signed in 2024.',
     'This matches the reference in our files.',
     'Please send me the budget for my records.',
     'Please provide a copy of our files.',
     'Please do not send my records. I only need the policy.'].each do |text|
      expect(review(text)).to be_nil
    end
    expect(review('Please send all emails about the contract for our records.').
      line).to eq('Name the records')
    expect(review("For my records, please send the budget. #{'a' * 800}").
      line).to eq('Keep it focused')
  end

  it 'distinguishes asking for new explanations from existing records' do
    expect(review('Please explain why you closed the library.').line).
      to eq('Ask for existing records')
    expect(review('Please send minutes explaining why the library closed.')).
      to be_nil
    expect(review('Why did you close the library? Please supply the ' \
                  'report recording the reasons.')).to be_nil
    expect(review('Please send the decision notice.',
                  subject: 'Why did you close the library?')).to be_nil
  end

  it 'measures the editable letter alone, in Unicode code points' do
    expect(review('🚍' * 799, subject: 'A' * 200)).to be_nil
    expect(review(" \u200b" + ("a\r\n" * 399) + "b ", whole: true)).to be_nil
    expect(review('🚍' * 800).line).to eq('Keep it focused')
    expect(review('é' * 1_999).line).to eq('Keep it focused')
    expect(review('é' * 2_000).line).to eq('Start with the essentials')
    expect(review('é' * 800, whole: true).line).to eq('Keep it focused')
  end
end
